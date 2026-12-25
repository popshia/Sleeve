import XCTest
@testable import SleeveCore

/// A Music library in memory. Writes follow the script's rules: a whole album or nothing.
final class FakeMusic: MusicLibrary, @unchecked Sendable {
    var isOpen = true
    var songs: [String: LocalTrack] = [:]
    var refuses: Set<String> = []        // songs that don't take new names
    var dieAfter: Int?                   // the write stops with an error after this many songs
    var stickyRejoin: Set<String> = []   // songs a rejoin leaves under the temporary name
    var writes = 0
    var onWrite: (() -> Void)?

    init(_ tracks: [LocalTrack]) { for t in tracks { songs[t.persistentID] = t } }

    func read(_ playlists: [String]?) async throws -> (tracks: [LocalTrack], missing: [String]) { (songs.values.sorted { $0.persistentID < $1.persistentID }, []) }
    func ids(_ playlists: [String]?) async throws -> [String] { Array(songs.keys) }
    func writable(_ ids: [String]) async throws -> Set<String> { Set(ids).intersection(songs.keys) }
    func selection() async throws -> (tracks: [LocalTrack], playlists: [String]) { ([], []) }
    func albumIDs() async throws -> [String: String] { [:] }
    func covers(_ tracks: [LocalTrack], in dir: URL) async -> [AlbumKey: String] { [:] }
    func delete(_ ids: [String]) async throws -> (gone: Set<String>, failed: [String: String]) { ([], [:]) }

    func write(_ albums: [AlbumWrite], playlists: [String], stopFile: URL,
               progress: @escaping @Sendable (Int, String) async -> Void) async throws -> [String: String] {
        writes += 1
        onWrite?()
        var res: [String: String] = [:], n = 0
        for a in albums {
            if FileManager.default.fileExists(atPath: stopFile.path) { a.songs.forEach { res[$0.id] = "stopped" }; continue }
            if a.whole, a.songs.contains(where: { refuses.contains($0.id) || songs[$0.id] == nil }) {
                for s in a.songs { res[s.id] = songs[s.id] == nil ? "not found" : refuses.contains(s.id) ? "unchanged" : "held" }
                continue
            }
            for s in a.songs {
                if let limit = dieAfter, n >= limit { throw MusicBridge.BridgeError.script("quit") }
                n += 1
                guard songs[s.id] != nil else { res[s.id] = "not found"; continue }
                for (f, v) in s.write { songs[s.id]!.set(Field(rawValue: f)!, v) }
                res[s.id] = "ok"
            }
        }
        return res
    }

    func rejoin(_ ids: [String]) async throws -> Set<String> {
        for id in stickyRejoin { songs[id]!.album += MusicBridge.rejoinSuffix }
        return stickyRejoin
    }
}

@MainActor
final class EngineTests: XCTestCase {
    var dir: URL!
    let domain = Bundle.main.bundleIdentifier ?? "xctest"  // the test runner's own settings, never Sleeve's

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
        UserDefaults.standard.setPersistentDomain([:], forName: domain)
        UserDefaults.standard.set(false, forKey: Pref.notify)       // there is no app here to notify for
        UserDefaults.standard.set(false, forKey: Pref.keepAwake)
        UserDefaults.standard.set("us", forKey: Pref.sourceStore)
    }

    override func tearDown() async throws { UserDefaults.standard.removePersistentDomain(forName: domain) }

    func engine(_ music: FakeMusic, catalog: Catalog? = nil) -> Engine {
        Engine(paths: Paths(support: dir.appendingPathComponent("support"), caches: dir.appendingPathComponent("caches")), music: music, catalog: catalog)
    }

    nonisolated static func track(_ id: String, _ name: String, album: String, number: Int = 1) -> LocalTrack {
        LocalTrack(persistentID: id, name: name, artist: "Yorushika", album: album, albumArtist: "Yorushika",
                   trackNumber: number, discNumber: 1, duration: 200, genre: "J-Pop")
    }

    /// An album whose songs get "<name>新" and whose album becomes "<album>新".
    func record(_ album: String, _ songs: [LocalTrack]) -> AlbumRecord {
        var r = AlbumRecord(key: songs[0].albumKey, displayArtist: "Yorushika", status: .change)
        r.memberIDs = songs.map(\.persistentID)
        r.changes = songs.map { TrackChange(persistentID: $0.persistentID, before: [.name: $0.name, .album: $0.album],
                                            after: [.name: $0.name + "新", .album: $0.album + "新"], title: $0.name) }
        return r
    }

    let one = [track("A1", "a", album: "One"), track("A2", "b", album: "One", number: 2)]
    let two = [track("B1", "c", album: "Two"), track("B2", "d", album: "Two", number: 2)]

    func backups() throws -> [Backup] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let history = dir.appendingPathComponent("support/History")
        return try FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil).map { try dec.decode(Backup.self, from: Data(contentsOf: $0)) }
    }

    func testWriteKeepsAFailedAlbumInReviewAndRestoreUndoesTheRest() async throws {
        let music = FakeMusic(one + two); music.refuses = ["B2"]
        let e = engine(music)
        e.review = [record("One", one), record("Two", two)]
        music.onWrite = { [self] in  // the backup is there before the first change
            XCTAssertEqual(try? backups().first?.open, [["A1", "A2"], ["B1", "B2"]])
        }
        let n = await e.write(e.review)
        XCTAssertEqual(n, 2)
        XCTAssertEqual(music.songs["A1"]?.album, "One新")
        XCTAssertEqual(music.songs["B1"]?.album, "Two")
        XCTAssertEqual(e.review.map(\.key.album), ["Two"])
        XCTAssertEqual(e.failures.count, 1)
        let b = try XCTUnwrap(e.history.first)
        XCTAssertNil(b.open)
        XCTAssertEqual(Set(b.failed!.keys), ["B1", "B2"])
        XCTAssertEqual(e.lastChange?.file, b.file)

        music.onWrite = nil
        music.songs["A1"]?.name = "mine"  // edited since: restoring brings the old name back, undoing that brings this one
        await e.restore(b)
        XCTAssertEqual(music.songs["A1"], one[0])
        XCTAssertEqual(e.history.first { $0.kind == "restore" }?.before["A1"]?[.name], "mine")
        XCTAssertNil(e.lastChange)
    }

    func testAWriteThatDiesHalfwayPutsTheAlbumBack() async throws {
        let music = FakeMusic(one + two); music.dieAfter = 3
        let e = engine(music)
        e.review = [record("One", one), record("Two", two)]
        music.onWrite = { if music.writes == 2 { music.dieAfter = nil } }
        let n = await e.write(e.review)
        XCTAssertEqual(n, 2)
        XCTAssertEqual(music.songs["A2"]?.name, "b新")
        XCTAssertEqual(music.songs["B1"], two[0])
        XCTAssertEqual(e.review.map(\.key.album), ["Two"])
        XCTAssertNil(e.history.first?.open)
    }

    func testAnInterruptedWriteIsSettledOnTheNextLaunch() async throws {
        var half = one
        half[0].name = "a新"; half[0].album = "One新"
        let music = FakeMusic(half)
        do {
            let e = engine(FakeMusic([]))
            let r = record("One", one)
            let b = Backup(file: "1-x.json", date: Date(), playlists: [], albums: ["One"],
                           before: Dictionary(uniqueKeysWithValues: r.changes.map { ($0.persistentID, $0.before) }),
                           after: Dictionary(uniqueKeysWithValues: r.changes.map { ($0.persistentID, $0.after) }), open: [["A1", "A2"]])
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            try enc.encode(b).write(to: e.historyDir.appendingPathComponent(b.file))
        }
        UserDefaults.standard.set(true, forKey: Pref.onboarded)
        let e = engine(music)
        for _ in 0..<100 where e.history.first?.open != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(e.history.first?.open)
        XCTAssertEqual(music.songs["A1"], one[0])
        XCTAssertEqual(e.history.first?.failed?.count, 2)
    }

    func testStopEndsAWriteWithoutCallingItAFailure() async throws {
        let music = FakeMusic(one)
        let e = engine(music)
        e.review = [record("One", one)]
        music.onWrite = { DispatchQueue.main.sync { MainActor.assumeIsolated { e.stop() } } }
        let n = await e.write(e.review)
        XCTAssertEqual(n, 0)
        XCTAssertEqual(music.songs["A1"], one[0])
        XCTAssertEqual(e.review.count, 1)
        XCTAssertTrue(e.failures.isEmpty)
        XCTAssertNil(e.writeIssue)
        XCTAssertNil(e.error)
        XCTAssertFalse(e.stopping)
    }

    func testRejoinAlwaysGivesTheNamesBack() async throws {
        let music = FakeMusic(one); music.stickyRejoin = ["A2"]
        let e = engine(music)
        await e.rejoin([record("One", one)])
        XCTAssertEqual(music.songs["A2"]?.album, "One")
        XCTAssertTrue(e.history.isEmpty)
        XCTAssertTrue(try backups().isEmpty)
    }

    func testADamagedListIsSetAsideNotReplaced() async throws {
        let support = dir.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("[{ half".utf8).write(to: support.appendingPathComponent("review.json"))
        let e = engine(FakeMusic([]))
        XCTAssertTrue(e.review.isEmpty)
        XCTAssertNotNil(e.error)
        let aside = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: support.path).first { $0.hasPrefix("review.json.broken-") })
        XCTAssertEqual(try String(contentsOf: support.appendingPathComponent(aside), encoding: .utf8), "[{ half")
    }

    /// A store that knows every album "X" as "X新", and can't answer about the one called Bad.
    func store() -> Catalog {
        Catalog(cacheDir: dir.appendingPathComponent("caches"), delay: 0, backoff: 0) { req in
            let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let albums = ["One": 1, "Bad": 2], term = q["term"] ?? "", native = q["country"] != "us"
            var code = 200, rows: [CatalogTrack] = []
            if req.url!.path.hasSuffix("search") {
                if term.hasPrefix("bad") { code = 400 }
                if term.hasPrefix("a ") { rows = [Self.row("a", "One", 1, 1)] }
            } else if q["id"] == "1" {
                rows = [Self.row(native ? "雨" : "a", native ? "雨と月" : "One", 1, 1), Self.row(native ? "月" : "b", native ? "雨と月" : "One", 1, 2)]
            }
            _ = albums
            struct Response: Encodable { var results: [CatalogTrack] }
            return (try JSONEncoder().encode(Response(results: rows)), HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    nonisolated static func row(_ name: String, _ album: String, _ id: Int, _ number: Int) -> CatalogTrack {
        var r = CatalogTrack(trackId: number, collectionId: id, trackName: name, artistName: "Yorushika", collectionName: album,
                             trackNumber: number, trackTimeMillis: 200_000, primaryGenreName: "J-Pop")
        r.wrapperType = "track"
        return r
    }

    func testARunSavesWhatItFindsAndTriesAFailedAlbumAgain() async throws {
        let music = FakeMusic(one + [Self.track("X", "bad", album: "Bad")])
        let e = engine(music, catalog: store())
        XCTAssertTrue(e.start(.newOnly))
        XCTAssertFalse(e.start(.newOnly))  // one at a time
        await e.finishRun()
        XCTAssertNil(e.error)
        XCTAssertEqual(e.review.map(\.key.album), ["One"])
        XCTAssertEqual(e.review.first?.changes.first?.after[.album], "雨と月")
        XCTAssertEqual(e.unanswered, 1)
        e.finishSaving()
        let seen = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: dir.appendingPathComponent("support/seen.json")))
        XCTAssertEqual(seen, ["A1", "A2"])  // the album without an answer is looked at again
        XCTAssertFalse(e.checkDue)
    }

    func testAnAutoWriteAlbumIsSavedInReviewUntilItIsWritten() async throws {
        let music = FakeMusic(one), saved = dir.appendingPathComponent("support/review.json")
        let e = engine(music, catalog: store())
        nonisolated(unsafe) var waiting: [String]?
        music.onWrite = {  // what a quit right now would leave on disk
            DispatchQueue.main.sync { MainActor.assumeIsolated { e.finishSaving() } }
            waiting = (try? JSONDecoder().decode([AlbumRecord].self, from: Data(contentsOf: saved)))?.map(\.key.album)
        }
        XCTAssertTrue(e.start(.newOnly, autoWrite: true))
        await e.finishRun()
        for _ in 0..<200 where e.lastRun == nil { try await Task.sleep(for: .milliseconds(50)) }  // the write comes after the run
        XCTAssertEqual(waiting, ["One"])
        XCTAssertEqual(music.songs["A1"]?.album, "雨と月")
        XCTAssertTrue(e.review.isEmpty)
    }

    func testBackgroundWritesFollowTheModeUntilSet() {
        Pref.register()
        let d = UserDefaults.standard
        XCTAssertFalse(Pref.backgroundWrites)
        d.set(true, forKey: Pref.autoWrite)
        XCTAssertTrue(Pref.backgroundWrites)
        d.set(false, forKey: Pref.backgroundAutoWrite)
        XCTAssertFalse(Pref.backgroundWrites)
    }

    func testAScheduledCheckIsDueByTheLastOne() {
        let e = engine(FakeMusic([])), d = UserDefaults.standard
        d.set(2.0, forKey: Pref.scheduleHours)
        d.set(Date().addingTimeInterval(-3600), forKey: Pref.lastCheck)
        XCTAssertFalse(e.checkDue)
        d.set(Date().addingTimeInterval(-3 * 3600), forKey: Pref.lastCheck)  // also after sleep or a relaunch
        XCTAssertTrue(e.checkDue)
    }
}
