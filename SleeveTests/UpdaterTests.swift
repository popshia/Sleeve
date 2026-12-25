import CryptoKit
import XCTest

final class UpdaterTests: XCTestCase {
    func testOnlyTheKeysOwnSignatureIsAccepted() throws {
        let key = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey(), dmg = Data("dmg".utf8)
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let sign = { (k: Curve25519.Signing.PrivateKey) in Data((try k.signature(for: dmg).base64EncodedString() + "\n").utf8) }
        XCTAssertTrue(Updater.isSigned(dmg, signature: try sign(key), key: pub))
        XCTAssertFalse(Updater.isSigned(dmg, signature: try sign(other), key: pub))
        XCTAssertFalse(Updater.isSigned(Data("changed".utf8), signature: try sign(key), key: pub))
        XCTAssertFalse(Updater.isSigned(dmg, signature: Data("<html>".utf8), key: pub))
    }

    /// Folders standing in for apps, each with its version in a file.
    func swap(old: String, others: [String] = [], staged: Bool = true) throws -> (apps: [String: String], opened: String) {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("sleeve-test-\(UUID())")
        func app(_ name: String, _ version: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try version.write(to: url.appendingPathComponent("version"), atomically: true, encoding: .utf8)
            return url
        }
        let oldApp = try app("Apps/" + old, "old")
        for o in others { _ = try app("Apps/" + o, "other") }
        let new = staged ? try app("staged.app", "new") : dir.appendingPathComponent("missing.app")
        let opened = dir.appendingPathComponent("opened"), opener = dir.appendingPathComponent("open")
        try "#!/bin/sh\nbasename \"$1\" > '\(opened.path)'\n".write(to: opener, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let p = try Updater.relauncher(pid: 999_999, old: oldApp, staged: new, target: dir.appendingPathComponent("Apps/Sleeve.app"),
                                       log: dir.appendingPathComponent("log"), open: opener.path)
        try p.run(); p.waitUntilExit()
        let names = try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("Apps").path)
        let apps = try names.reduce(into: [:]) { $0[$1] = try String(contentsOf: dir.appendingPathComponent("Apps/\($1)/version"), encoding: .utf8) }
        return (apps, try String(contentsOf: opened, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testSwapReplacesTheOldAppUnderEitherName() throws {
        for (old, others) in [("Sleeve.app", []), ("ReTag.app", []), ("ReTag.app", ["Sleeve.app"])] {
            let out = try swap(old: old, others: others)
            XCTAssertEqual(out.apps, ["Sleeve.app": "new"])
            XCTAssertEqual(out.opened, "Sleeve.app")
        }
    }

    func testAFailedSwapKeepsAndReopensTheOldApp() throws {
        for old in ["Sleeve.app", "ReTag.app"] {
            let out = try swap(old: old, staged: false)
            XCTAssertEqual(out.apps, [old: "old"])
            XCTAssertEqual(out.opened, old)
        }
    }
}
