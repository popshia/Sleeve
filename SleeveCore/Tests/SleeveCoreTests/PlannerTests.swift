import XCTest
@testable import SleeveCore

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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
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

    func testSongMissingFromTheTargetStoreMakesTheAlbumPartial() async throws {
        // Taiwan sells the album without its second song: that song would keep its old name under the new album name
        var p = try planner(tw: [], names: .own)
        var second = seed
        second.persistentID = "B"; second.name = "Bonus"; second.trackNumber = 6
        var bonus = row("Bonus", "Seiseidoudou")
        bonus.trackId = 2; bonus.trackNumber = 6
        try JSONEncoder().encode([row("Gedosanka", "Seiseidoudou"), bonus]).write(to: p.catalog.albumFile(id, "us"))
        let rec = try await p.resolve([(seed.albumKey, seed, [seed, second])])[0]
        XCTAssertEqual(rec.status, .partial)
        XCTAssertFalse(rec.isConfident)
        XCTAssertEqual(rec.changes.map(\.after), [[.name: "外道讃歌"]])  // no album name for part of an album
    }

    func testGenreSkipsStoresItsNamesDoNotComeFrom() async throws {
        // a J-Pop album found in the US store, with each song's own store: Taiwan is never looked up
        var p = try planner(tw: [], names: .own)
        try FileManager.default.removeItem(at: p.catalog.albumFile(id, "tw"))
        let rec = try await p.resolve([(seed.albumKey, seed, [seed])])[0]
        XCTAssertEqual(rec.changes.first?.after, [.name: "外道讃歌", .album: "生生動動"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.catalog.albumFile(id, "tw").path))
    }

    func testEnglishAlbumGetsUSNames() async throws {
        // a Western album that a Chinese-language library shows with the Taiwan store's names
        let song = LocalTrack(persistentID: "B", name: "Halo", artist: "碧昂絲", album: "雙面碧昂絲", albumArtist: "碧昂絲",
                              trackNumber: 5, discNumber: 1, duration: 270, genre: "流行")
        func row(_ artist: String, _ album: String) -> CatalogTrack {
            CatalogTrack(trackId: 1, collectionId: id, trackName: "Halo", artistName: artist, collectionName: album,
                         trackNumber: 5, trackTimeMillis: 270_000, primaryGenreName: "Pop")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        struct Response: Encodable { var results: [CatalogTrack] }
        let search = Catalog.cacheName("search", ["term": "Halo 碧昂絲", "entity": "song", "country": "tw", "limit": "25"])
        try JSONEncoder().encode(Response(results: [row("碧昂絲", "雙面碧昂絲")])).write(to: dir.appendingPathComponent(search))
        for (store, rows) in [("tw", [row("碧昂絲", "雙面碧昂絲")]), ("jp", [row("Beyoncé", "I AM...SASHA FIERCE")]),
                              ("us", [row("Beyoncé", "I AM...SASHA FIERCE")])] {
            try JSONEncoder().encode(rows).write(to: dir.appendingPathComponent("album-\(store)-\(id).json"))
        }
        var p = Planner(catalog: Catalog(cacheDir: dir), lookupStores: ["tw"], regions: [.jp, .tw, .en], names: .own)
        let rec = try await p.resolve([(song.albumKey, song, [song])])[0]
        XCTAssertEqual(rec.region, .en)
        XCTAssertEqual(rec.changes.first?.after[.album], "I AM...SASHA FIERCE")
        XCTAssertEqual(rec.changes.first?.after[.artist], "Beyoncé")
    }

    func testWebSearchFindsAlbumUnderAnotherStoresNames() async throws {
        // a new single the search API doesn't list yet: the web search runs in Taiwan, the library shows US names
        let song = LocalTrack(persistentID: "C", name: "K21 Cypher: Rap Is…", artist: "Soft Lipa", album: "K21 Cypher: Rap Is… - Single",
                              albumArtist: "Soft Lipa", trackNumber: 1, discNumber: 1, duration: 372, genre: "Chinese Hip-Hop")
        func row(_ name: String) -> CatalogTrack {
            CatalogTrack(trackId: 1, collectionId: id, trackName: name, artistName: "Soft Lipa", collectionName: "\(name) - Single",
                         trackNumber: 1, trackTimeMillis: 372_352, primaryGenreName: "Chinese Hip-Hop")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        struct Response: Encodable { var results: [CatalogTrack] }
        for store in ["tw", "us"] {
            let search = Catalog.cacheName("search", ["term": "\(song.name) \(song.artist)", "entity": "song", "country": store, "limit": "25"])
            try JSONEncoder().encode(Response(results: [])).write(to: dir.appendingPathComponent(search))
        }
        try JSONEncoder().encode([id]).write(to: dir.appendingPathComponent(Catalog.cacheName("web", ["term": song.name, "country": "tw"])))
        for (store, name) in [("tw", "K21 Cypher: 饒舌歌"), ("us", "K21 Cypher: Rap Is…")] {
            try JSONEncoder().encode([row(name)]).write(to: dir.appendingPathComponent("album-\(store)-\(id).json"))
        }
        var p = Planner(catalog: Catalog(cacheDir: dir), lookupStores: ["tw", "us"], regions: [.tw], names: .taiwan)
        let rec = try await p.resolve([(song.albumKey, song, [song])])[0]
        XCTAssertEqual(rec.collectionId, id)
        XCTAssertEqual(rec.changes.first?.after, [.name: "K21 Cypher: 饒舌歌", .album: "K21 Cypher: 饒舌歌 - Single"])
    }

    func testJapanNamesWhenTaiwanDoesNotSellTheAlbum() async throws {
        let taiwan = try await resolve(tw: [], names: .taiwan)
        XCTAssertEqual(taiwan, [.name: "外道讃歌", .album: "生生動動"])
    }
}

/// Spotting the same songs twice in a split group.
final class DuplicateTests: XCTestCase {
    func record(_ artist: String, _ songs: [(String, Int, String?)]) -> AlbumRecord {
        var r = AlbumRecord(key: AlbumKey(album: "hue", albumArtist: artist), displayArtist: "hue", status: .noChange, collectionId: 1)
        r.memberIDs = songs.map(\.0)
        r.members = songs.map { Member(id: $0.0, disc: 1, track: $0.1, cloud: $0.2, title: "Song \($0.1)") }
        return r
    }

    func testOwnFilesAndAppleMusicCopies() {
        let own = record("", [("o1", 1, "uploaded"), ("o2", 2, "matched"), ("o3", 3, "uploaded")])
        let am = record("hue", [("a1", 1, "subscription"), ("a2", 2, "subscription")])
        let dup = Planner.duplicates([own, am])
        XCTAssertEqual(dup?.own, ["o1", "o2"])  // o3 has no Apple Music twin: it stays
        XCTAssertEqual(dup?.appleMusic, ["a1", "a2"])
    }

    func testADifferentSongAtTheSameNumberStays() {
        // the Apple Music re-release has a bonus song at 2, so only song 1 is in the library twice
        var am = record("hue", [("a1", 1, "subscription"), ("a2", 2, "subscription")])
        am.members![1].title = "Bonus"
        XCTAssertEqual(Planner.duplicates([record("", [("o1", 1, "uploaded"), ("o2", 2, "uploaded")]), am])?.own, ["o1"])
        var untitled = record("", [("o1", 1, "uploaded")])
        untitled.members![0].title = nil  // saved before song names were kept: never a twin
        XCTAssertNil(Planner.duplicates([untitled, record("hue", [("a1", 1, "subscription")])]))
    }

    func testDifferentNamesAreNotDuplicates() {
        let a = record("Sorry Youth", [("a1", 1, "subscription")])
        let b = record("拍謝少年", [("b1", 2, "subscription")])
        XCTAssertNil(Planner.duplicates([a, b]))
        XCTAssertNil(Planner.duplicates([record("", [("o1", 1, nil)]), record("hue", [("a1", 1, "subscription")])]))  // status unknown
    }
}
