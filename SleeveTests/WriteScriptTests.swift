import XCTest
@testable import SleeveCore

/// The write script itself, run by osascript against a made-up Music.
final class WriteScriptTests: XCTestCase {
    struct Song { var id: String, name: String, album: String; var refuses: [String] = [], ignores: [String] = [] }
    struct Outcome: Decodable { var res: [String: String]; var songs: [String: [String: String]] }

    /// Runs the script on these songs. `refuses`: fields whose change throws; `ignores`: fields that keep the old value.
    func run(_ songs: [Song], _ albums: [AlbumWrite], stopped: Bool = false) async throws -> Outcome {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plan = dir.appendingPathComponent("plan.json"), stop = dir.appendingPathComponent("stop")
        struct Plan: Encodable { var playlists: [String]; var albums: [AlbumWrite] }
        try JSONEncoder().encode(Plan(playlists: [], albums: albums)).write(to: plan)
        if stopped { try Data().write(to: stop) }
        let data = songs.map { ["id": [$0.id], "name": [$0.name], "album": [$0.album], "refuses": $0.refuses, "ignores": $0.ignores] }
        let fake = """
        const songs = \(String(decoding: try JSONEncoder().encode(data), as: UTF8.self)).map(s => (
          {persistentID: s.id[0], name: s.name[0], album: s.album[0], refuses: s.refuses, ignores: s.ignores}));
        const track = s => new Proxy({}, {
          get: (_, f) => () => s[f],
          set: (_, f, v) => { if (s.refuses.includes(f)) throw new Error("no"); if (!s.ignores.includes(f)) s[f] = v; return true; }});
        const list = {tracks: {id: () => songs.map((_, i) => i), persistentID: () => songs.map(s => s.persistentID), byId: i => track(songs[i]),
                               whose: q => () => songs.filter(s => s.persistentID === q.persistentID).map(track)}, id: () => 1};
        const playlists = Object.defineProperties(() => [], {name: {value: () => []}, id: {value: () => []}});
        const FakeMusic = () => ({libraryPlaylists: [list], playlists});
        """
        let script = fake + MusicBridge.writeJS.replacingOccurrences(of: "Application(\"Music\")", with: "FakeMusic()") + """

        const write = run;
        run = argv => JSON.stringify({res: JSON.parse(write(argv)), songs: Object.fromEntries(songs.map(s => [s.persistentID, {name: s.name, album: s.album}]))});
        """
        return try JSONDecoder().decode(Outcome.self, from: try await MusicBridge.osa(script, [plan.path, dir.appendingPathComponent("progress").path, stop.path]))
    }

    func album(_ songs: [(id: String, old: String)], from: String = "Old", whole: Bool = true) -> AlbumWrite {
        AlbumWrite(songs: songs.map { .init(id: $0.id, expect: ["name": $0.old, "album": from], write: ["name": $0.old + "!", "album": "New"]) }, whole: whole)
    }

    func testWritesEverySongOfAnAlbum() async throws {
        let out = try await run([Song(id: "A", name: "a", album: "Old"), Song(id: "B", name: "b", album: "Old")], [album([("A", "a"), ("B", "b")])])
        XCTAssertEqual(out.res, ["A": "ok", "B": "ok"])
        XCTAssertEqual(out.songs, ["A": ["name": "a!", "album": "New"], "B": ["name": "b!", "album": "New"]])
    }

    func testAFailingSongPutsTheAlbumBackAndLeavesOthersWritten() async throws {
        let songs = [Song(id: "A", name: "a", album: "Old"), Song(id: "B", name: "b", album: "Old", refuses: ["album"]),
                     Song(id: "C", name: "c", album: "Old", ignores: ["name"]), Song(id: "D", name: "d", album: "Old")]
        let out = try await run(songs, [album([("A", "a"), ("B", "b")]), album([("C", "c")]), album([("D", "d")])])
        XCTAssertEqual(out.res, ["A": "held", "B": "error: no", "C": "unchanged", "D": "ok"])
        XCTAssertEqual(out.songs["A"], ["name": "a", "album": "Old"])
        XCTAssertEqual(out.songs["B"], ["name": "b", "album": "Old"])
        XCTAssertEqual(out.songs["C"], ["name": "c", "album": "Old"])
        XCTAssertEqual(out.songs["D"], ["name": "d!", "album": "New"])
    }

    func testNothingIsWrittenOverAnEditOrWithoutEverySong() async throws {
        let songs = [Song(id: "A", name: "a", album: "Old"), Song(id: "B", name: "mine", album: "Old"), Song(id: "C", name: "c", album: "Old")]
        let out = try await run(songs, [album([("A", "a"), ("B", "b")]), album([("C", "c"), ("gone", "x")])])
        XCTAssertEqual(out.res, ["A": "held", "B": "changed", "C": "held", "gone": "not found"])
        XCTAssertEqual(out.songs, ["A": ["name": "a", "album": "Old"], "B": ["name": "mine", "album": "Old"], "C": ["name": "c", "album": "Old"]])
    }

    func testARestoreGoesOnWithoutAMissingSong() async throws {
        let out = try await run([Song(id: "A", name: "a", album: "Old")], [album([("A", "a"), ("gone", "x")], whole: false)])
        XCTAssertEqual(out.res, ["A": "ok", "gone": "not found"])
    }

    func testStopLeavesTheRestAlone() async throws {
        let out = try await run([Song(id: "A", name: "a", album: "Old")], [album([("A", "a")])], stopped: true)
        XCTAssertEqual(out.res, ["A": "stopped"])
        XCTAssertEqual(out.songs["A"], ["name": "a", "album": "Old"])
    }
}
