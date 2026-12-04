import Foundation

/// Resolves albums against the catalog. Music.app access stays outside, so this is testable.
public struct Planner: Sendable {
    public var catalog: Catalog
    public var sourceStore: String
    public var regions: Set<Region>

    public init(catalog: Catalog, sourceStore: String = "gb", regions: Set<Region> = [.jp, .tw]) {
        self.catalog = catalog; self.sourceStore = sourceStore; self.regions = regions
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
    public func resolve(_ batch: [Group], searching: @Sendable (AlbumKey, String?) async -> Void = { _, _ in }) async throws -> [AlbumRecord] {
        var recs: [AlbumRecord] = [], hits: [Int: CatalogTrack] = [:]
        for (i, g) in batch.enumerated() {
            try Task.checkCancellation()
            await searching(g.key, nil)
            var rec = AlbumRecord(key: g.key, displayArtist: g.key.albumArtist.isEmpty ? g.seed.artist : g.key.albumArtist, status: .notFound)
            rec.memberIDs = g.members.map(\.persistentID)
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
            } else if let hit = Matcher.findCollection(g.seed, in: try await catalog.searchSong(term, store: sourceStore)),
                      let cid = hit.collectionId {
                rec.collectionId = cid
                rec.artwork = hit.artworkUrl100
                hits[i] = hit
                await searching(g.key, hit.artworkUrl100)
            }
            recs.append(rec)
        }
        let ids = hits.values.compactMap(\.collectionId)
        guard !ids.isEmpty else { return recs }
        let source = try await catalog.albumTracks(ids, store: sourceStore)
        let jpAll = try await catalog.albumTracks(ids, store: "jp")
        let twAll = try await catalog.albumTracks(ids, store: "tw")
        for (i, hit) in hits {
            let g = batch[i], cid = hit.collectionId!
            let src = source[cid] ?? [], jp = jpAll[cid] ?? [], tw = twAll[cid] ?? []
            let matched = Matcher.matchMembers(g.members, source: src)
            guard let (region, evidence) = Matcher.pickRegion(genre: hit.primaryGenreName ?? g.seed.genre, jp: jp, tw: tw) else {
                recs[i].status = .notJPTW
                continue
            }
            recs[i].region = region
            recs[i].evidence = evidence
            guard regions.contains(region) else { recs[i].status = .disabledRegion; continue }
            let writes = Matcher.planAlbum(members: g.members, matched: matched, source: src, target: region == .jp ? jp : tw)
            let byID = Dictionary(g.members.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            recs[i].changes = writes.keys.sorted().compactMap { pid in
                guard let t = byID[pid], let after = writes[pid] else { return nil }
                return TrackChange(persistentID: pid, before: after.keys.reduce(into: [:]) { $0[$1] = t.value($1) }, after: after)
            }
            recs[i].status = matched.count < g.members.count ? .partial : (recs[i].changes.isEmpty ? .noChange : .change)
        }
        return recs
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
