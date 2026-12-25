import XCTest
@testable import SleeveCore

final class ArtistTests: XCTestCase {
    let map = ArtistNames.map([ArtistChoice(keep: "GorDoN", others: ["國蛋"]), ArtistChoice(keep: "Soft Lipa", others: ["蛋堡"])])

    func testRenameReplacesWholeNamesOnly() {
        XCTAssertEqual(ArtistNames.rename("國蛋 & 蛋堡", map), "GorDoN & Soft Lipa")
        XCTAssertEqual(ArtistNames.rename("White Noise (feat. 蛋堡)", map), "White Noise (feat. Soft Lipa)")
        XCTAssertEqual(ArtistNames.rename("顏社煮場秀: 國蛋 Live", map), "顏社煮場秀: GorDoN Live")
        XCTAssertEqual(ArtistNames.rename("蛋堡的歌", map), "蛋堡的歌")
        XCTAssertEqual(ArtistNames.rename("Soft Lipa", map), "Soft Lipa")
        // a name inside the kept one stays, and a doubled name goes back to the kept one
        let asia = ["Asiaboy": "Asiaboy 禁藥王", "Asiaboy 禁藥王 禁藥王": "Asiaboy 禁藥王"]
        XCTAssertEqual(ArtistNames.rename("Asiaboy 禁藥王", asia), "Asiaboy 禁藥王")
        XCTAssertEqual(ArtistNames.rename("Asiaboy 禁藥王 禁藥王", asia), "Asiaboy 禁藥王")
        XCTAssertEqual(ArtistNames.rename("Asiaboy & 國蛋", asia), "Asiaboy 禁藥王 & 國蛋")
    }

    func testSongAndAlbumNamesChangeOnlyInTheFeaturingPart() {
        let lucky = ["LUCKY": "Lucky"]
        XCTAssertEqual(ArtistNames.rename("GET LUCKY", field: .name, lucky), "GET LUCKY")
        XCTAssertEqual(ArtistNames.rename("Run (feat. LUCKY & 國蛋)", field: .name, lucky), "Run (feat. Lucky & 國蛋)")
        XCTAssertEqual(ArtistNames.rename("Run [with LUCKY]", field: .album, lucky), "Run [with Lucky]")
        XCTAssertEqual(ArtistNames.rename("LUCKY & 國蛋", field: .artist, lucky), "Lucky & 國蛋")
    }

    func testKeptNamesDropChangesThatWouldUndoThem() {
        let c = TrackChange(persistentID: "a", before: [.artist: "GorDoN", .name: "Steak"], after: [.artist: "國蛋", .name: "牛排"])
        XCTAssertEqual(ArtistNames.apply(map, to: c)?.after, [.name: "牛排"])
        XCTAssertNil(ArtistNames.apply(map, to: TrackChange(persistentID: "b", before: [.artist: "GorDoN"], after: [.artist: "國蛋"])))
    }

    func testGroupsJoinPairsAndCaseVariants() {
        func t(_ id: String, _ artist: String) -> LocalTrack {
            LocalTrack(persistentID: id, name: id, artist: artist, album: "A", albumArtist: artist, trackNumber: 1, discNumber: 1, duration: 1, genre: "")
        }
        let lib = [t("1", "GorDoN"), t("2", "GorDoN"), t("3", "國蛋 & 蛋堡"), t("4", "VAUNDY"), t("5", "Vaundy"), t("6", "Solo")]
        let g = ArtistNames.groups(pairs: ArtistNames.pairs("GorDoN & Soft Lipa", "國蛋 & 蛋堡") + [("Jerry Li", "李權哲")], library: lib)
        XCTAssertEqual(g.map(\.names), [["GorDoN", "國蛋"], ["VAUNDY", "Vaundy"], ["蛋堡", "Soft Lipa"]])
        XCTAssertEqual(g[0].songs, ["GorDoN": 2, "國蛋": 1])
    }

    func testRenamesListsOnlySongsThatChange() {
        let a = LocalTrack(persistentID: "1", name: "Run (feat. 國蛋)", artist: "Solo", album: "A", albumArtist: "Solo", trackNumber: 1, discNumber: 1, duration: 1, genre: "")
        let b = LocalTrack(persistentID: "2", name: "國蛋", artist: "蛋堡的歌", album: "A", albumArtist: "", trackNumber: 1, discNumber: 1, duration: 1, genre: "")
        let plan = ArtistNames.renames(in: [a, b], map)
        XCTAssertEqual(plan.after, ["1": [.name: "Run (feat. GorDoN)"]])
        XCTAssertEqual(plan.before, ["1": [.name: "Run (feat. 國蛋)"]])
    }
}
