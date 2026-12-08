import Foundation

/// Where the new names come from.
public enum NameSource: String, Codable, Sendable {
    case taiwan  // the Taiwan store for every song; the Japan store only for albums Taiwan doesn't sell
    case own     // each song's own store: Japan for Japanese songs, Taiwan for Taiwanese songs
    // English songs always take the US store's names.
}

/// Resolves albums against the catalog. Music.app access stays outside, so this is testable.
public struct Planner: Sendable {
    public var catalog: Catalog
    /// Stores to find songs in by the names Music shows now, tried in order. The store that finds a song moves
    /// to the front, so a library that matches one store (usually) pays for one search per album.
    public var lookupStores: [String]
    public var regions: Set<Region>
    public var names: NameSource

    public init(catalog: Catalog, lookupStores: [String] = ["gb"], regions: Set<Region> = [.jp, .tw, .en], names: NameSource = .own) {
        self.catalog = catalog; self.lookupStores = lookupStores; self.regions = regions; self.names = names
    }

    /// Albums to check, in playlist order. Library copies are folded into each group so album fields
    /// are written to every copy (or none) and Music never splits the album.
    public static func groups(sourceTracks: [LocalTrack], libraryTracks: [LocalTrack],
                              only: Set<String>? = nil) -> [Group] {
        var byAlbum: [AlbumKey: [String: LocalTrack]] = [:]
        for t in libraryTracks + sourceTracks { byAlbum[t.albumKey, default: [:]][t.persistentID] = t }
        var seen = Set<AlbumKey>(), out: [(AlbumKey, LocalTrack, [LocalTrack])] = []
        for t in sourceTracks where !t.album.isEmpty && !seen.contains(t.albumKey) {
            if let only, !only.contains(t.persistentID) { continue }
            seen.insert(t.albumKey)
            let members = (byAlbum[t.albumKey] ?? [:]).values.sorted { ($0.discNumber, $0.trackNumber) < ($1.discNumber, $1.trackNumber) }
            out.append((t.albumKey, t, members))
        }
        return out
    }

    public typealias Group = (key: AlbumKey, seed: LocalTrack, members: [LocalTrack])

    /// Local names that are already in a CJK script everywhere: nothing to restore.
    public static func alreadyOriginal(_ t: LocalTrack) -> Bool {
        Matcher.isCJK(t.name) && Matcher.isCJK(t.album) && Matcher.isCJK(t.artist)
    }

    /// Resolve a batch of albums: one search per album, then the album lookups for the whole batch
    /// in a few requests (3 requests per 10 albums instead of 30). `searching` reports progress.
    public mutating func resolve(_ batch: [Group], searching: @Sendable (AlbumKey, String?) async -> Void = { _, _ in }) async throws -> [AlbumRecord] {
        var recs: [AlbumRecord] = [], hits: [Int: (track: CatalogTrack, store: String)] = [:]
        for (i, g) in batch.enumerated() {
            try Task.checkCancellation()
            await searching(g.key, nil)
            var rec = AlbumRecord(key: g.key, displayArtist: g.key.albumArtist.isEmpty ? g.seed.artist : g.key.albumArtist, status: .notFound)
            rec.memberIDs = g.members.map(\.persistentID)
            rec.members = g.members.map { Member(id: $0.persistentID, disc: $0.discNumber, track: $0.trackNumber, cloud: $0.cloud) }
            let term = "\(g.seed.name) \(g.seed.artist)"
            if Self.alreadyOriginal(g.seed) {
                // one search in the matching store, only to learn the catalog album for split detection
                let store = Matcher.has(g.seed.name + g.seed.album + g.seed.artist, Matcher.kana) ? "jp" : "tw"
                if let h = Matcher.findCollection(g.seed, in: try await catalog.searchSong(term, store: store)) {
                    rec.collectionId = h.collectionId
                    rec.artwork = h.artworkUrl100
                    await searching(g.key, h.artworkUrl100)
                }
                rec.status = .noChange
            } else if let (hit, store) = try await find(g.seed, term: term), let cid = hit.collectionId {
                rec.collectionId = cid
                rec.artwork = hit.artworkUrl100
                hits[i] = (hit, store)
                await searching(g.key, hit.artworkUrl100)
            }
            recs.append(rec)
        }
        let ids = hits.values.compactMap(\.track.collectionId)
        guard !ids.isEmpty else { return recs }
        var source: [Int: [CatalogTrack]] = [:]  // each album as listed in the store that found it
        for (store, found) in Dictionary(grouping: hits.values, by: \.store) {
            source.merge(try await catalog.albumTracks(found.compactMap(\.track.collectionId), store: store)) { a, _ in a }
        }
        // only the stores each album needs: a genre that settles the region leaves just the store the names come
        // from, a region turned off leaves none, so a batch of such albums skips whole requests
        let byGenre = hits.values.reduce(into: [Int: Region]()) { out, h in
            out[h.track.collectionId!] = Matcher.region(genre: h.track.primaryGenreName ?? "")
        }
        func needing(_ keep: (Region?) -> Bool) -> [Int] { ids.filter { keep(byGenre[$0]) } }
        let regions = regions, names = names
        let off = { (r: Region?) in r.map { !regions.contains($0) } ?? false }
        let twAll = try await catalog.albumTracks(needing { !off($0) && ($0 != .jp || names == .taiwan) }, store: "tw")
        let jpAll = try await catalog.albumTracks(needing { r in !off(r) && r != .tw && (r != .jp || names == .own) }
                                                  + needing { $0 == .jp && !off($0) && names == .taiwan }.filter { twAll[$0]?.isEmpty ?? true },
                                                  store: "jp")
        let usAll = regions.contains(.en) ? try await catalog.albumTracks(needing { $0 == nil }, store: "us") : [:]
        for (i, (hit, _)) in hits {
            let g = batch[i], cid = hit.collectionId!
            let src = source[cid] ?? [], jp = jpAll[cid] ?? [], tw = twAll[cid] ?? [], us = usAll[cid] ?? []
            let matched = Matcher.matchMembers(g.members, source: src)
            guard let (region, evidence) = Matcher.pickRegion(genre: hit.primaryGenreName ?? g.seed.genre, jp: jp, tw: tw, us: us) else {
                recs[i].status = .notJPTW
                continue
            }
            recs[i].region = region
            recs[i].evidence = evidence
            guard regions.contains(region) else { recs[i].status = .disabledRegion; continue }
            let target = switch (region, names) {
            case (.en, _): us
            case (_, .own): region == .jp ? jp : tw
            case (_, .taiwan): tw.isEmpty && region == .jp ? jp : tw  // a Japanese album Taiwan doesn't sell keeps the Japan store's names
            }
            guard !target.isEmpty else { recs[i].status = .notInStore; continue }  // no names to take: not "already fine"
            let writes = Matcher.planAlbum(members: g.members, matched: matched, source: src, target: target, latin: region == .en)
            let byID = Dictionary(g.members.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            recs[i].changes = writes.keys.sorted().compactMap { pid in
                guard let t = byID[pid], let after = writes[pid] else { return nil }
                return TrackChange(persistentID: pid, before: after.keys.reduce(into: [:]) { $0[$1] = t.value($1) }, after: after, title: t.name)
            }
            recs[i].status = matched.count < g.members.count ? .partial : (recs[i].changes.isEmpty ? .noChange : .change)
        }
        return recs
    }

    /// The catalog song for this local track, from the first store that lists it under the same names.
    mutating func find(_ seed: LocalTrack, term: String) async throws -> (CatalogTrack, String)? {
        for (n, store) in lookupStores.enumerated() {
            if let hit = Matcher.findCollection(seed, in: try await catalog.searchSong(term, store: store)) {
                if n > 0 { lookupStores.remove(at: n); lookupStores.insert(store, at: 0) }
                return (hit, store)
            }
        }
        return nil
    }

    /// Songs that are in the library twice, once as your own file and once from Apple Music, spread over the
    /// albums of one split group. Music shows the two copies as two albums when their album artists differ.
    /// Only songs with a twin on the same disc and track count: a song in one copy only stays out.
    public static func duplicates(_ group: [AlbumRecord]) -> (own: [String], appleMusic: [String])? {
        let members = group.flatMap { $0.members ?? [] }.filter { $0.cloud != nil && $0.track > 0 }
        var own: [String] = [], appleMusic: [String] = []
        for (_, same) in Dictionary(grouping: members, by: { [$0.disc, $0.track] }) {
            let am = same.filter(\.isAppleMusic), mine = same.filter { !$0.isAppleMusic }
            guard !am.isEmpty && !mine.isEmpty else { continue }
            own += mine.map(\.id); appleMusic += am.map(\.id)
        }
        return own.isEmpty ? nil : (own.sorted(), appleMusic.sorted())
    }

    /// Local albums that are really one catalog album under different names (a split album).
    /// Returns groups of records sharing a collection ID, each group sorted by size.
    public static func splitAlbums(_ records: [AlbumRecord]) -> [[AlbumRecord]] {
        // shortcut: only albums seen in a run are compared; turn on "whole library" to cover everything
        Dictionary(grouping: records.filter { $0.collectionId != nil }, by: { $0.collectionId! })
            .values.filter { Set($0.map(\.key)).count > 1 }
            .map { $0.sorted { $0.key.album < $1.key.album } }
            .sorted { $0[0].key.album < $1[0].key.album }
    }
}
