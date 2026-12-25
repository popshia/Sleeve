import XCTest
@testable import SleeveCore

/// Pacing, retries and failures, against a made-up store.
final class CatalogTests: XCTestCase {
    /// Counts requests and answers them.
    actor Store {
        var urls: [URL] = [], times: [Date] = []
        let answer: @Sendable (URL, Int) throws -> (Int, String)
        init(_ answer: @escaping @Sendable (URL, Int) throws -> (Int, String)) { self.answer = answer }
        func fetch(_ r: URLRequest) throws -> (Data, URLResponse) {
            urls.append(r.url!); times.append(Date())
            let (code, body) = try answer(r.url!, urls.count)
            return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    func catalog(_ store: Store, delay: TimeInterval = 0) -> Catalog {
        Catalog(cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())"), delay: delay, backoff: 0) { try await store.fetch($0) }
    }

    func testRequestsThatStartTogetherAreSpaced() async throws {
        let store = Store { _, _ in (200, #"{"results":[]}"#) }
        let c = catalog(store, delay: 0.2)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<4 { g.addTask { _ = try await c.searchSong("song \(i)", store: "us") } }
            try await g.waitForAll()
        }
        let t = await store.times
        for (a, b) in zip(t, t.dropFirst()) { XCTAssertGreaterThan(b.timeIntervalSince(a), 0.15) }
    }

    func testThrottlingIsRetriedAndRefusalsAreNot() async throws {
        let busy = Store { _, n in n < 3 ? (403, "") : (200, #"{"results":[]}"#) }
        _ = try await catalog(busy).searchSong("x", store: "us")
        var n = await busy.urls.count
        XCTAssertEqual(n, 3)
        let refused = Store { _, _ in (400, "") }
        do { _ = try await catalog(refused).searchSong("x", store: "us"); XCTFail("should throw") } catch { XCTAssertTrue(error is Catalog.LookupError) }
        n = await refused.urls.count
        XCTAssertEqual(n, 1)
    }

    func testOneBadAlbumIsLeftOutOfABatch() async throws {
        // the store refuses any request with album 2 in it
        let store = Store { url, _ in
            let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "id" }!.value!.split(separator: ",")
            if ids.contains("2") { return (400, "") }
            return (200, #"{"results":[\#(ids.map { #"{"wrapperType":"track","trackId":\#($0),"collectionId":\#($0)}"# }.joined(separator: ","))]}"#)
        }
        let out = try await catalog(store).albumTracks([1, 2, 3], store: "us")
        XCTAssertEqual(Set(out.keys), [1, 3])
    }

    func track(_ i: Int) -> LocalTrack {
        LocalTrack(persistentID: "\(i)", name: "Song \(i)", artist: "A", album: "Album \(i)", albumArtist: "A", trackNumber: 1, discNumber: 1, duration: 100, genre: "")
    }

    func testAFailedLookupCostsOneAlbumButAnOutageEndsTheRun() async throws {
        let batch = (1...3).map { i in (key: track(i).albumKey, seed: track(i), members: [track(i)]) }
        let one = Store { url, _ in url.absoluteString.contains("Song%202") ? (400, "") : (200, #"{"results":[]}"#) }
        var p = Planner(catalog: catalog(one), lookupStores: ["us"])
        let recs = try await p.resolve(batch)
        XCTAssertEqual(recs.map(\.status), [.notFound, .lookupFailed, .notFound])

        let down = Store { _, _ in (503, "") }
        var q = Planner(catalog: catalog(down), lookupStores: ["us"])
        do { _ = try await q.resolve(batch); XCTFail("should throw") } catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
        let offline = Store { _, _ in throw URLError(.notConnectedToInternet) }
        var r = Planner(catalog: catalog(offline), lookupStores: ["us"])
        do { _ = try await r.resolve(batch); XCTFail("should throw") } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        let n = await offline.urls.count
        XCTAssertEqual(n, 4)  // the first album's tries, not every album's
    }

    func testNotSoldHereIsAskedAgainAfterTwoDays() async throws {
        let store = Store { _, _ in (200, #"{"results":[]}"#) }
        let c = catalog(store)
        _ = try await c.albumTracks([7], store: "tw")
        _ = try await c.albumTracks([7], store: "tw")
        var n = await store.urls.count
        XCTAssertEqual(n, 1)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 24 * 3600)], ofItemAtPath: c.albumFile(7, "tw").path)
        _ = try await c.albumTracks([7], store: "tw")
        n = await store.urls.count
        XCTAssertEqual(n, 2)
    }
}
