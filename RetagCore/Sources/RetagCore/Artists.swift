import Foundation

/// One artist's name you chose to keep, and the names it replaces (the same artist in other languages).
public struct ArtistChoice: Codable, Hashable, Sendable {
    public var keep: String
    public var others: [String]

    public init(keep: String, others: [String]) { self.keep = keep; self.others = others }
}

/// The names of one artist found in the library or the catalog, with how many songs use each now.
public struct ArtistGroup: Codable, Hashable, Sendable {
    public var names: [String]
    public var songs: [String: Int]

    public init(names: [String], songs: [String: Int]) { self.names = names; self.songs = songs }

    /// Names that songs in the library use now.
    public var inUse: [String] { names.filter { (songs[$0] ?? 0) > 0 } }
}

public enum ArtistNames {
    /// Other name -> the name to keep.
    public static func map(_ choices: [ArtistChoice]) -> [String: String] {
        var out: [String: String] = [:]
        for c in choices { for o in c.others where o != c.keep { out[o] = c.keep } }
        return out
    }

    /// `s` with every other name replaced by the name to keep, only where it stands as a whole name: next to a
    /// space, punctuation or the ends ("GorDoN & 蛋堡", "(feat. 蛋堡)"), never inside a longer word.
    public static func rename(_ s: String, _ map: [String: String]) -> String {
        guard !map.isEmpty, !s.isEmpty else { return s }
        var out = s
        for (from, to) in map.sorted(by: { $0.key.count > $1.key.count }) where out.contains(from) {
            var result = "", rest = out[...]
            while let r = rest.range(of: from) {
                let before = r.lowerBound == out.startIndex ? nil : out[out.index(before: r.lowerBound)]
                let after = r.upperBound == out.endIndex ? nil : out[r.upperBound]
                let whole = !(before.map(isWordChar) ?? false) && !(after.map(isWordChar) ?? false)
                result += String(rest[..<r.lowerBound]) + (whole ? to : from)
                rest = out[r.upperBound...]
            }
            out = result + rest
        }
        return out
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// The single artists in a credit: "國蛋 & 蛋堡", "A, B & C", "A feat. B".
    public static func split(_ credit: String) -> [String] {
        credit.split(separator: #/\s*(?:&|,|、|＆)\s*|\s+(?:x|X|feat\.|ft\.|with)\s+/#)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Two credits for the same song (two stores, or before and after a write) paired artist by artist.
    public static func pairs(_ a: String, _ b: String) -> [(String, String)] {
        let x = split(a), y = split(b)
        guard x.count == y.count else { return [] }
        return zip(x, y).filter { $0 != $1 }
    }

    /// Names joined by `pairs`, and names in the library that differ only in case or width (VAUNDY, Vaundy),
    /// counted in the library's songs. Only artists with at least one song.
    public static func groups(pairs: [(String, String)], library: [LocalTrack]) -> [ArtistGroup] {
        var songs: [String: Int] = [:]
        for t in library { for n in Set(split(t.artist) + split(t.albumArtist)) { songs[n, default: 0] += 1 } }
        var root: [String: String] = [:]
        func find(_ n: String) -> String { var n = n; while let r = root[n], r != n { n = r }; return n }
        func join(_ a: String, _ b: String) {
            if root[a] == nil { root[a] = a }
            if root[b] == nil { root[b] = b }
            root[find(b)] = find(a)
        }
        for (a, b) in pairs { join(a, b) }
        for (_, same) in Dictionary(grouping: songs.keys, by: Planner.loose) where same.count > 1 && !Planner.loose(same[0]).isEmpty {
            for n in same.dropFirst() { join(same[0], n) }
        }
        return Dictionary(grouping: root.keys, by: find).values
            .map { names in ArtistGroup(names: names.sorted { (songs[$0] ?? 0, $1) > (songs[$1] ?? 0, $0) },
                                        songs: names.reduce(into: [:]) { $0[$1] = songs[$1] ?? 0 }) }
            .filter { !$0.inUse.isEmpty }
            .sorted { ($0.inUse.count > 1 ? 0 : 1, $0.names[0]) < ($1.inUse.count > 1 ? 0 : 1, $1.names[0]) }
    }

    /// A planned change with the kept names put back: fields that end up as they are now are dropped.
    public static func apply(_ map: [String: String], to change: TrackChange) -> TrackChange? {
        guard !map.isEmpty else { return change }
        var c = change
        for (f, v) in change.after {
            let kept = rename(v, map)
            if kept == change.before[f] { c.after[f] = nil; c.before[f] = nil } else { c.after[f] = kept }
        }
        return c.after.isEmpty ? nil : c
    }
}
