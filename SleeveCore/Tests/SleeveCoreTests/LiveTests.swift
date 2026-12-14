import XCTest
@testable import SleeveCore

/// Hits the real iTunes API. Run with: SLEEVE_LIVE=1 swift test --filter LiveTests
final class LiveTests: XCTestCase {
    func testBatchedResolveAgainstCatalog() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SLEEVE_LIVE"] == "1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-live-\(UUID())")
        var planner = Planner(catalog: Catalog(cacheDir: dir))
        func t(_ pid: String, _ name: String, _ artist: String, _ album: String, _ no: Int, _ dur: Double, _ genre: String) -> LocalTrack {
            LocalTrack(persistentID: pid, name: name, artist: artist, album: album, albumArtist: artist,
                       trackNumber: no, discNumber: 1, duration: dur, genre: genre)
        }
        let a = t("A", "Gedosanka", "FantasticYouth", "Gedosanka - Single", 1, 269, "J-Pop")
        let b = t("B", "Same Old Same Old", "GorDoN", "Earlier This Morning - EP", 4, 206, "Chinese Hip-Hop")
        let c = t("C", "晴る", "ヨルシカ", "二人称", 8, 273, "Alternative")
        let recs = try await planner.resolve([(a.albumKey, a, [a]), (b.albumKey, b, [b]), (c.albumKey, c, [c])])
        XCTAssertEqual(recs[0].changes.first?.after[.name], "外道讃歌")
        XCTAssertEqual(recs[0].region, .jp)
        XCTAssertEqual(recs[1].region, .tw)
        XCTAssertEqual(recs[1].changes.first?.after[.artist], "國蛋")
        XCTAssertEqual(recs[2].status, .noChange)  // already original: no gb search, no lookups
        print(recs.map { "\($0.key.album): \($0.status) \($0.changes.map(\.after))" })
    }

    /// Not sold in the US store: Music shows the UK store's English names, so gb must be tried after us.
    func testEnglishNamesFromUKStore() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SLEEVE_LIVE"] == "1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-live-\(UUID())")
        var planner = Planner(catalog: Catalog(cacheDir: dir), lookupStores: ["tw", "us", "gb"], names: .taiwan)
        let a = LocalTrack(persistentID: "A", name: "Harugatomori - When Spring Glows", artist: "Kenshi Yonezu",
                           album: "Harugatomori - When Spring Glows - Single", albumArtist: "Kenshi Yonezu",
                           trackNumber: 1, discNumber: 1, duration: 204.8, genre: "J-Pop")
        let recs = try await planner.resolve([(a.albumKey, a, [a])])
        XCTAssertEqual(recs[0].region, .jp)
        XCTAssertEqual(recs[0].changes.first?.after[.name], "春が灯り - When Spring Glows")
        XCTAssertEqual(recs[0].changes.first?.after[.artist], "米津玄師")
    }
}
