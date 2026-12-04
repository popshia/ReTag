import XCTest
@testable import RetagCore

/// Planner.resolve against a seeded catalog cache, so no network is needed.
final class PlannerTests: XCTestCase {
    let id = 100
    let seed = LocalTrack(persistentID: "A", name: "Gedosanka", artist: "FantasticYouth", album: "Seiseidoudou",
                          albumArtist: "FantasticYouth", trackNumber: 5, discNumber: 1, duration: 270, genre: "J-Pop")

    func row(_ name: String, _ album: String, genre: String = "J-Pop") -> CatalogTrack {
        CatalogTrack(trackId: 1, collectionId: id, trackName: name, artistName: "FantasticYouth", collectionName: album,
                     trackNumber: 5, trackTimeMillis: 270_000, primaryGenreName: genre)
    }

    /// A cache where the US store finds the song, the Japan store has its Japanese names and Taiwan has `tw`.
    func planner(tw: [CatalogTrack], names: NameSource, genre: String = "J-Pop") throws -> Planner {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retag-test-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        struct Response: Encodable { var results: [CatalogTrack] }
        let search = Catalog.cacheName("search", ["term": "Gedosanka FantasticYouth", "entity": "song", "country": "us", "limit": "25"])
        try enc.encode(Response(results: [row("Gedosanka", "Seiseidoudou", genre: genre)])).write(to: dir.appendingPathComponent(search))
        for (store, rows) in [("us", [row("Gedosanka", "Seiseidoudou")]), ("jp", [row("外道讃歌", "生生動動")]), ("tw", tw)] {
            try enc.encode(rows).write(to: dir.appendingPathComponent("album-\(store)-\(id).json"))
        }
        return Planner(catalog: Catalog(cacheDir: dir), lookupStores: ["us"], regions: [.jp, .tw], names: names)
    }

    func resolve(tw: [CatalogTrack], names: NameSource) async throws -> [Field: String]? {
        var p = try planner(tw: tw, names: names)
        let rec = try await p.resolve([(seed.albumKey, seed, [seed])])[0]
        XCTAssertEqual(rec.region, .jp)
        return rec.changes.first?.after
    }

    func testTaiwanNamesWinWhenTaiwanSellsTheAlbum() async throws {
        let tw = [row("外道讚歌", "生生動動（台）")]
        let taiwan = try await resolve(tw: tw, names: .taiwan)
        XCTAssertEqual(taiwan, [.name: "外道讚歌", .album: "生生動動（台）"])
        let own = try await resolve(tw: tw, names: .own)
        XCTAssertEqual(own, [.name: "外道讃歌", .album: "生生動動"])
    }

    func testAlbumMissingFromItsOwnStoreIsNotCalledFine() async throws {
        // a Taiwanese album (by genre) that the Taiwan store doesn't list: nothing to take names from
        var p = try planner(tw: [], names: .own, genre: "Mandopop")
        let rec = try await p.resolve([(seed.albumKey, seed, [seed])])[0]
        XCTAssertEqual(rec.region, .tw)
        XCTAssertEqual(rec.status, .notInStore)
        XCTAssertTrue(rec.changes.isEmpty)
    }

    func testJapanNamesWhenTaiwanDoesNotSellTheAlbum() async throws {
        let taiwan = try await resolve(tw: [], names: .taiwan)
        XCTAssertEqual(taiwan, [.name: "外道讃歌", .album: "生生動動"])
    }
}
