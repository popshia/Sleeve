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

extension ModelsTests {
    func testStatusFromANewerVersionDoesNotLoseTheList() throws {
        let r = AlbumRecord(key: AlbumKey(album: "A", albumArtist: "B"), displayArtist: "B", status: .change)
        let json = String(decoding: try JSONEncoder().encode([r, r]), as: UTF8.self)
        let range = try XCTUnwrap(json.range(of: "\"change\""))
        let back = try JSONDecoder().decode([AlbumRecord].self, from: Data(json.replacingCharacters(in: range, with: "\"brandNew\"").utf8))
        XCTAssertEqual(back.map(\.status), [.notFound, .change])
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

    let a = AlbumKey(album: "A", albumArtist: ""), b = AlbumKey(album: "B", albumArtist: "")
    func at(_ s: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + s) }

    func testLaterDecisionWins() {
        let start = SharedMemory(kept: [a]).stamped(since: SharedMemory(), at: at(0))
        var here = start, there = start
        here.kept = []; here = here.stamped(since: start, at: at(10))       // taken back here
        there.kept = [a, b]; there = there.stamped(since: start, at: at(5))  // another album kept there, earlier
        XCTAssertEqual(here.merged(with: there).kept, [b])
        XCTAssertEqual(there.merged(with: here), here.merged(with: there))
        var again = there
        again.kept = [b]; let gone = again
        again.kept = [a, b]; again = again.stamped(since: gone, at: at(20))  // kept again, later
        XCTAssertEqual(here.merged(with: again).kept, [a, b])
    }

    func testLatestArtistNameWins() {
        let en = ArtistChoice(keep: "GorDoN", others: ["國蛋"]), zh = ArtistChoice(keep: "國蛋", others: ["GorDoN"])
        let one = SharedMemory(artists: [en]).stamped(since: SharedMemory(), at: at(0))
        let two = SharedMemory(artists: [zh]).stamped(since: SharedMemory(), at: at(9))
        XCTAssertEqual(one.merged(with: two).artists, [zh])
        XCTAssertEqual(two.merged(with: one).artists, [zh])
        var forgot = two
        forgot.artists = []; forgot = forgot.stamped(since: two, at: at(20))
        XCTAssertEqual(forgot.merged(with: two).artists, [])
    }

    func testSharedFileMergesAndNeverReplacesOneItCannotRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-\(UUID())/memory.json")
        let one = SharedMemory(kept: [a]).stamped(since: SharedMemory(), at: at(0))
        XCTAssertEqual(try SharedFile.sync(file, local: one, joining: true), one)
        let two = SharedMemory(kept: [b]).stamped(since: SharedMemory(), at: at(1))
        XCTAssertEqual(try SharedFile.sync(file, local: two, joining: false).kept, [a, b])
        XCTAssertEqual(try SharedFile.sync(file, local: one, joining: false).kept, [a, b])

        // Sleeve 4.0.1 saves without dates: what it dropped is dropped, what was decided here since then stays
        try JSONEncoder().encode(SharedMemory(kept: [b])).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: at(10)], ofItemAtPath: file.path)
        let now = SharedMemory(dismissed: [a], kept: [a, b]).stamped(since: SharedMemory(kept: [a, b], stamps: one.stamps), at: at(20))
        let out = try SharedFile.sync(file, local: now, joining: false)
        XCTAssertEqual(out.kept, [b])
        XCTAssertEqual(out.dismissed, [a])

        try Data("{ half".utf8).write(to: file)
        XCTAssertThrowsError(try SharedFile.sync(file, local: one, joining: false))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{ half")
    }
}
