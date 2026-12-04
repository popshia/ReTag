import Foundation

/// A track as Music.app reports it (library track or playlist entry).
public struct LocalTrack: Codable, Hashable, Sendable {
    public var persistentID: String
    public var name: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var trackNumber: Int
    public var discNumber: Int
    public var duration: Double
    public var genre: String

    public init(persistentID: String, name: String, artist: String, album: String, albumArtist: String,
                trackNumber: Int, discNumber: Int, duration: Double, genre: String) {
        self.persistentID = persistentID; self.name = name; self.artist = artist; self.album = album
        self.albumArtist = albumArtist; self.trackNumber = trackNumber; self.discNumber = discNumber
        self.duration = duration; self.genre = genre
    }

    public var albumKey: AlbumKey { AlbumKey(album: album, albumArtist: albumArtist) }

    public func value(_ field: Field) -> String {
        switch field {
        case .name: name
        case .artist: artist
        case .album: album
        case .albumArtist: albumArtist
        }
    }
}

/// Music.app groups an album by album name + album artist; so do we.
public struct AlbumKey: Codable, Hashable, Sendable {
    public var album: String
    public var albumArtist: String
}

/// The four fields retag rewrites.
public enum Field: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case name, artist, album, albumArtist
    public var label: String {
        switch self {
        case .name: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .albumArtist: "Album artist"
        }
    }
    public var isAlbumLevel: Bool { self == .album || self == .albumArtist }
}

public enum Region: String, Codable, CaseIterable, Sendable {
    case jp, tw
    public var store: String { rawValue }
    public var label: String { self == .jp ? "Japanese" : "Taiwanese" }
}

/// Why a region was chosen. Weak evidence sends an album to review instead of auto-writing it.
public enum Evidence: String, Codable, Sendable {
    case genre, scriptDiff, singleStore, sameHan
    public var isStrong: Bool { self == .genre || self == .scriptDiff || self == .sameHan }
}

/// One song row from the iTunes Search / Lookup API.
public struct CatalogTrack: Codable, Hashable, Sendable {
    public var wrapperType: String?
    public var trackId: Int?
    public var collectionId: Int?
    public var trackName: String?
    public var artistName: String?
    public var collectionName: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var trackTimeMillis: Double?
    public var primaryGenreName: String?
    public var artworkUrl100: String?

    public init(wrapperType: String? = "track", trackId: Int?, collectionId: Int? = nil, trackName: String?,
                artistName: String?, collectionName: String?, trackNumber: Int?, discNumber: Int? = 1,
                trackTimeMillis: Double?, primaryGenreName: String? = nil, artworkUrl100: String? = nil) {
        self.wrapperType = wrapperType; self.trackId = trackId; self.collectionId = collectionId
        self.trackName = trackName; self.artistName = artistName; self.collectionName = collectionName
        self.trackNumber = trackNumber; self.discNumber = discNumber; self.trackTimeMillis = trackTimeMillis
        self.primaryGenreName = primaryGenreName; self.artworkUrl100 = artworkUrl100
    }

    func text(_ field: Field) -> String? {
        switch field {
        case .name: trackName
        case .artist: artistName
        case .album: collectionName
        case .albumArtist: nil
        }
    }
}

public struct TrackChange: Codable, Hashable, Sendable {
    public var persistentID: String
    public var before: [Field: String]
    public var after: [Field: String]
}

public enum AlbumStatus: String, Codable, Sendable {
    case change, partial, noChange, notJPTW, notFound, disabledRegion
    public var label: String {
        switch self {
        case .change: "Change"
        case .partial: "Partial"
        case .noChange: "Already fine"
        case .notJPTW: "Not JP/TW"
        case .notFound: "Not found"
        case .disabledRegion: "Region off"
        }
    }
}

/// The outcome of resolving one local album.
public struct AlbumRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: AlbumKey { key }
    public var key: AlbumKey
    public var displayArtist: String
    public var status: AlbumStatus
    public var region: Region?
    public var evidence: Evidence?
    public var collectionId: Int?
    public var artwork: String?
    public var changes: [TrackChange]
    public var memberIDs: [String] = []
    public var written = false

    public init(key: AlbumKey, displayArtist: String, status: AlbumStatus, region: Region? = nil,
                evidence: Evidence? = nil, collectionId: Int? = nil, artwork: String? = nil, changes: [TrackChange] = []) {
        self.key = key; self.displayArtist = displayArtist; self.status = status; self.region = region
        self.evidence = evidence; self.collectionId = collectionId; self.artwork = artwork; self.changes = changes
    }

    /// Safe to write without a human look: complete album, strong evidence, and artist-only renames
    /// only when the genre itself says JP/TW.
    public var isConfident: Bool {
        guard status == .change, let evidence, evidence.isStrong else { return false }
        return evidence == .genre || changes.contains { $0.after[.name] != nil || $0.after[.album] != nil }
    }

    public func artworkURL(size: Int) -> URL? {
        artwork.flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "\(size)x\(size)")) }
    }
}
