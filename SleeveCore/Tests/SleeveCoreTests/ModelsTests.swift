import XCTest
@testable import SleeveCore

final class ModelsTests: XCTestCase {
    func track(_ id: String, _ name: String) -> LocalTrack {
        LocalTrack(persistentID: id, name: name, artist: "ヨルシカ", album: "あぶく - Single", albumArtist: "ヨルシカ",
                   trackNumber: 1, discNumber: 1, duration: 200, genre: "J-Pop")
    }

    func change(_ id: String, from: String, to: String) -> TrackChange {
        TrackChange(persistentID: id, before: [.name: from, .artist: "Yorushika"], after: [.name: to, .artist: "ヨルシカ"])
    }

    /// Songs already renamed (on another Mac) lose their change; songs still old or missing from Music keep it.
    func testDroppingApplied() {
        var r = AlbumRecord(key: AlbumKey(album: "あぶく - Single", albumArtist: "ヨルシカ"), displayArtist: "ヨルシカ", status: .change)
        r.changes = [change("A", from: "Bubble", to: "あぶく"), change("B", from: "Rain", to: "雨"), change("C", from: "Sun", to: "太陽")]
        var old = track("B", "Rain"); old.artist = "Yorushika"
        let left = r.droppingApplied(["A": track("A", "あぶく"), "B": old])
        XCTAssertEqual(left.changes.map(\.persistentID), ["B", "C"])
        XCTAssertTrue(r.droppingApplied(["A": track("A", "あぶく"), "B": track("B", "雨"), "C": track("C", "太陽")]).changes.isEmpty)
    }
}

/// A Mac's first sync with what other Macs shared.
final class SharedMemoryTests: XCTestCase {
    func testFirstSyncJoinsLocalDecisionsAndSharedArtistChoiceWins() {
        let a = AlbumKey(album: "Stay Sober", albumArtist: "Jerry Li"), b = AlbumKey(album: "33", albumArtist: "HYUKOH")
        let shared = SharedMemory(dismissed: [a], kept: [a], artists: [ArtistChoice(keep: "Jerry Li", others: ["李權哲"])])
        let local = SharedMemory(dismissed: [b], kept: [b], artists: [ArtistChoice(keep: "李權哲", others: ["Jerry Li"]),
                                                                       ArtistChoice(keep: "GorDoN", others: ["國蛋"])])
        let out = shared.joined(with: local)
        XCTAssertEqual(out.dismissed, [a, b])
        XCTAssertEqual(out.kept, [a, b])
        XCTAssertEqual(out.artists, [ArtistChoice(keep: "Jerry Li", others: ["李權哲"]), ArtistChoice(keep: "GorDoN", others: ["國蛋"])])
        XCTAssertEqual(SharedMemory().joined(with: local), local)  // nothing shared yet: this Mac's decisions start it
    }
}
