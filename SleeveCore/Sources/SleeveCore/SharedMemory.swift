import Foundation

/// What you decided about names, shared with Sleeve on your other Macs through iCloud Drive.
/// Only names: Music gives the same song a different ID on every Mac.
public struct SharedMemory: Codable, Equatable, Sendable {
    public var dismissed: Set<AlbumKey> = []   // removed from the not-found list
    public var kept: Set<AlbumKey> = []        // "Keep current names"
    public var artists: [ArtistChoice] = []    // the name kept for an artist

    public init(dismissed: Set<AlbumKey> = [], kept: Set<AlbumKey> = [], artists: [ArtistChoice] = []) {
        self.dismissed = dismissed; self.kept = kept; self.artists = artists
    }

    /// A Mac's first sync: what it decided on its own joins what is already shared. For an artist both decided
    /// about, the shared choice wins.
    public func joined(with local: SharedMemory) -> SharedMemory {
        var out = self
        out.dismissed.formUnion(local.dismissed)
        out.kept.formUnion(local.kept)
        for c in local.artists {
            let names = Set([c.keep] + c.others)
            if !out.artists.contains(where: { !names.isDisjoint(with: [$0.keep] + $0.others) }) { out.artists.append(c) }
        }
        return out
    }
}
