import XCTest
@testable import SleeveCore

final class MatcherTests: XCTestCase {
    func local(_ pid: String, _ name: String, _ no: Int, album: String = "Seiseidoudou",
               artist: String = "FantasticYouth", dur: Double = 270) -> LocalTrack {
        LocalTrack(persistentID: pid, name: name, artist: artist, album: album, albumArtist: artist,
                   trackNumber: no, discNumber: 1, duration: dur, genre: "J-Pop")
    }

    func row(_ id: Int, _ name: String, _ no: Int, _ album: String, artist: String = "FantasticYouth", ms: Double = 270000) -> CatalogTrack {
        CatalogTrack(trackId: id, trackName: name, artistName: artist, collectionName: album, trackNumber: no, trackTimeMillis: ms)
    }

    lazy var src = [row(1, "Gedosanka", 5, "Seiseidoudou"), row(2, "Yamu", 14, "Seiseidoudou")]
    lazy var jp = [row(1, "外道讃歌", 5, "生生動動"), row(2, "夜夢", 14, "生生動動")]

    func testFindCollectionNeedsExactAlbumAndDuration() {
        XCTAssertEqual(Matcher.findCollection(local("A", "Gedosanka", 5), in: src)?.trackId, 1)
        XCTAssertNil(Matcher.findCollection(local("A", "Gedosanka", 5, album: "Other"), in: src))
        XCTAssertNil(Matcher.findCollection(local("A", "Gedosanka", 5, dur: 200), in: src))
    }

    func testCompleteAlbumWritesAlbumFieldsToEveryTrack() {
        let members = [local("A", "Gedosanka", 5), local("B", "Yamu", 14)]
        let plan = Matcher.planAlbum(members: members, matched: Matcher.matchMembers(members, source: src), source: src, target: jp)
        XCTAssertEqual(plan["A"], [.name: "外道讃歌", .album: "生生動動"])
        XCTAssertEqual(plan["B"]?[.album], "生生動動")
    }

    func testPartialAlbumNeverTouchesAlbumFields() {
        let members = [local("A", "Gedosanka", 5), local("C", "Unknown bonus track", 99)]
        let plan = Matcher.planAlbum(members: members, matched: Matcher.matchMembers(members, source: src), source: src, target: jp)
        XCTAssertEqual(plan, ["A": [.name: "外道讃歌"]])
    }

    func testLatinNamesAreKept() {
        let members = [local("A", "First Love", 1, album: "First Love")]
        let s = [row(9, "First Love", 1, "First Love")]
        XCTAssertTrue(Matcher.planAlbum(members: members, matched: Matcher.matchMembers(members, source: s), source: s, target: s).isEmpty)
    }

    func testPickRegion() {
        XCTAssertEqual(Matcher.pickRegion(genre: "J-Pop", jp: [], tw: [])?.0, .jp)
        XCTAssertEqual(Matcher.pickRegion(genre: "Chinese Hip-Hop", jp: [row(1, "Same Old", 1, "EP")], tw: [])?.0, .tw)
        XCTAssertEqual(Matcher.pickRegion(genre: "Alternative", jp: jp, tw: [])?.0, .jp)  // JP store only
        XCTAssertEqual(Matcher.pickRegion(genre: "Reggae", jp: [row(1, "紡", 1, "紡")], tw: [row(1, "Tumugu", 1, "Tumugu")])?.1, .scriptDiff)
        XCTAssertEqual(Matcher.pickRegion(genre: "Hip-Hop/Rap", jp: [row(1, "陪你失敗", 1, "X")], tw: [row(1, "陪你失敗", 1, "X")])?.1, .sameHan)
        XCTAssertEqual(Matcher.pickRegion(genre: "Rock", jp: [row(1, "シルエット", 1, "TIME")], tw: [row(1, "シルエット", 1, "TIME")])?.0, .jp)
        XCTAssertNil(Matcher.pickRegion(genre: "Rock", jp: [row(1, "スウィート・ホーム・アラバマ", 1, "セカンド・ヘルピング")],
                                        tw: [row(1, "Sweet Home Alabama", 1, "Second Helping")]))  // katakana transliteration
        XCTAssertNil(Matcher.pickRegion(genre: "Pop", jp: [row(1, "元気", 1, "X")], tw: [row(1, "元氣", 1, "X")]))
        XCTAssertNil(Matcher.pickRegion(genre: "R&B/Soul", jp: [row(1, "Kid", 1, "25", artist: "Haruno")],
                                        tw: [row(1, "Kid", 1, "25", artist: "春野")]))  // artist alone is not evidence
    }

    func testEnglishAlbumsGetUSNames() {
        func us(_ name: String, _ album: String, _ artist: String, genre: String) -> CatalogTrack {
            CatalogTrack(trackId: 1, trackName: name, artistName: artist, collectionName: album, trackNumber: 1,
                         trackTimeMillis: 270000, primaryGenreName: genre)
        }
        // Taiwan translates the album and artist, the US store keeps the English originals
        let tw = [row(1, "Halo", 1, "雙面碧昂絲", artist: "碧昂絲")], usRows = [us("Halo", "I AM...SASHA FIERCE", "Beyoncé", genre: "Pop")]
        let pick = Matcher.pickRegion(genre: "流行樂", jp: [row(1, "Halo", 1, "I AM...SASHA FIERCE", artist: "ビヨンセ")], tw: tw, us: usRows)
        XCTAssertEqual(pick?.0, .en)
        let members = [local("A", "Halo", 1, album: "雙面碧昂絲", artist: "碧昂絲")]
        let plan = Matcher.planAlbum(members: members, matched: Matcher.matchMembers(members, source: tw), source: tw,
                                     target: usRows, latin: true)
        XCTAssertEqual(plan["A"], [.album: "I AM...SASHA FIERCE", .artist: "Beyoncé", .albumArtist: "Beyoncé"])
        // the US store translates Taiwanese titles; the Japan store's Han or Taiwan's Chinese titles keep them Taiwanese
        XCTAssertNotEqual(Matcher.pickRegion(genre: "Punk", jp: [row(1, "長途夜車", 1, "進擊下半場")], tw: [row(1, "長途夜車", 1, "進擊下半場")],
                                             us: [us("Southbound Night Bus", "Begin The Second Half", "Fire EX.", genre: "Punk")])?.0, .en)
        XCTAssertNotEqual(Matcher.pickRegion(genre: "Indie Rock", jp: [], tw: [row(1, "大風吹", 1, "醜奴兒")],
                                             us: [us("Simon Says", "The Servile", "No Party for Cao Dong", genre: "Indie Rock")])?.0, .en)
        XCTAssertNotEqual(Matcher.pickRegion(genre: "", jp: [], tw: [row(1, "Love", 1, "X")], us: [us("Love", "X", "IU", genre: "K-Pop")])?.0, .en)
    }

    func testGroupsFoldLibraryCopiesIn() {
        let pl = local("P", "Gedosanka", 5)
        let lib = [local("L1", "Yamu", 14), local("L2", "Other", 1, album: "Different")]
        let g = Planner.groups(sourceTracks: [pl], libraryTracks: lib)
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(Set(g[0].members.map(\.persistentID)), ["P", "L1"])
        XCTAssertTrue(Planner.groups(sourceTracks: [pl], libraryTracks: lib, only: ["X"]).isEmpty)  // incremental skips seen
    }

    func testCacheNameIsStable() {
        // import_cache.py computes the same name; keep both in sync
        XCTAssertEqual(Catalog.cacheName("search", ["term": "外道讃歌 FantasticYouth", "country": "gb", "entity": "song", "limit": "25"]),
                       "search-\(Self.fnv("search?country=gb&entity=song&limit=25&term=外道讃歌 FantasticYouth")).json")
    }

    static func fnv(_ s: String) -> String {
        String(s.unicodeScalars.reduce(into: UInt64(1469598103934665603)) { h, c in h = (h ^ UInt64(c.value)) &* 1099511628211 }, radix: 16)
    }

    func testConfidenceAndSplitDetection() {
        var a = AlbumRecord(key: AlbumKey(album: "Seiseidoudou", albumArtist: "FY"), displayArtist: "FY", status: .change,
                            region: .jp, evidence: .scriptDiff, collectionId: 7,
                            changes: [TrackChange(persistentID: "A", before: [.album: "Seiseidoudou"], after: [.album: "生生動動"])])
        XCTAssertTrue(a.isConfident)
        a.evidence = .singleStore
        XCTAssertFalse(a.isConfident)
    }

    func song(_ id: String, _ name: String, _ album: String, _ albumArtist: String, track: Int, duration: Double = 200) -> LocalTrack {
        LocalTrack(persistentID: id, name: name, artist: "x", album: album, albumArtist: albumArtist,
                   trackNumber: track, discNumber: 1, duration: duration, genre: "")
    }

    func testSplitAlbumsFindsAlikeNamesWithSharedSongs() {
        let tracks = [
            // the same album: a curly apostrophe and a trailing space
            song("a1", "Fifteen", "Fearless (Taylor's Version)", "Taylor Swift", track: 2),
            song("a2", "Fifteen", "Fearless (Taylor’s Version) ", "Taylor Swift", track: 2),
            // same name, other album artist, but the same songs: 周杰倫 and Jay Chou
            song("b1", "晴天", "葉惠美", "周杰倫", track: 3, duration: 269), song("b2", "以父之名", "葉惠美", "周杰倫", track: 1),
            song("c1", "Sunny Day", "葉惠美 ", "Jay Chou", track: 3, duration: 270), song("c2", "In the Name of the Father", "葉惠美 ", "Jay Chou", track: 1),
            // two different albums with a common name: one song that happens to match isn't enough
            song("d1", "Bohemian Rhapsody", "Greatest Hits", "Queen", track: 1), song("d2", "Another One", "Greatest Hits", "Queen", track: 2),
            song("e1", "Dancing Queen", "Greatest Hits", "ABBA", track: 1), song("e2", "Waterloo", "Greatest Hits", "ABBA", track: 2, duration: 170),
        ]
        let groups = Planner.splitAlbums(tracks).map { $0.map(\.key.album).sorted() }
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.contains(["Fearless (Taylor's Version)", "Fearless (Taylor’s Version) "]))
        XCTAssertTrue(groups.contains(["葉惠美", "葉惠美 "]))
    }

    func testSplitAlbumsJoinsAlbumsARunFoundToBeOne() {
        let tracks = [song("a", "Gedosanka", "Seiseidoudou", "FY", track: 5), song("b", "外道讃歌", "生生動動", "FY", track: 5),
                      song("c", "Other", "Else", "FY", track: 1)]
        let known = [AlbumRecord(key: AlbumKey(album: "Seiseidoudou", albumArtist: "FY"), displayArtist: "FY", status: .change, collectionId: 7),
                     AlbumRecord(key: AlbumKey(album: "生生動動", albumArtist: "FY"), displayArtist: "FY", status: .noChange, collectionId: 7)]
        XCTAssertEqual(Planner.splitAlbums(tracks, known: known).map { $0.map(\.key.album) }, [["Seiseidoudou", "生生動動"]])
    }

    func testSplitAlbumsJoinsSongsThatFillTheTrackNumbersAndKeepsReleasesApart() {
        let tracks = [song("a", "Diary", "EP", "GorDoN", track: 1), song("b", "Dope", "EP", "GorDoN", track: 2),
                      song("c", "Better", "EP", "GorDoN", track: 3), song("d", "Same Old", "EP", "國蛋", track: 4),
                      song("e", "Funny", "EP", "GorDoN", track: 5),
                      song("f", "Late", "Hits", "Queen", track: 1), song("g", "Bohemian", "Hits", "Queen", track: 3),
                      song("h", "Dancing", "Hits", "ABBA", track: 7),
                      song("i", "飛ぶ時", "Fly", "Vaundy & yama", track: 1), song("j", "飛ぼうよ", "Fly", "Vaundy & yama", track: 2),
                      song("k", "飛ぶ時", "Fly", "yama & Vaundy", track: 1), song("l", "飛ぼうよ", "Fly", "yama & Vaundy", track: 2)]
        let known = [AlbumRecord(key: AlbumKey(album: "Fly", albumArtist: "Vaundy & yama"), displayArtist: "", status: .noChange, collectionId: 1),
                     AlbumRecord(key: AlbumKey(album: "Fly", albumArtist: "yama & Vaundy"), displayArtist: "", status: .noChange, collectionId: 2)]
        XCTAssertEqual(Planner.splitAlbums(tracks, known: known).map { $0.map(\.key.albumArtist) }, [["GorDoN", "國蛋"]])
    }

    func testSplitAlbumsFindsSameNamesThatMusicFiledTwice() {
        let tracks = [song("a", "Time to Roll", "Dr. Paper", "國蛋", track: 1), song("b", "1, 2, 1, 2", "Dr. Paper", "國蛋", track: 2),
                      song("c", "入口", "Dr. Paper", "國蛋", track: 3), song("d", "Whole", "Fine", "X", track: 1)]
        let filed = ["a": "A1", "b": "A2", "c": "A2", "d": "B"]
        let groups = Planner.splitAlbums(tracks, filedAs: filed)
        XCTAssertEqual(groups.map { $0.map(\.memberIDs) }, [[["a"], ["b", "c"]]])
        XCTAssertEqual(Set(groups[0].map(\.key)).count, 1)
    }
}
