import AppKit
import CryptoKit
import SwiftUI

/// Checks GitHub for a newer release and installs its dmg in place of the running app.
/// Reads the public releases Atom feed rather than the REST API, which allows only 60 anonymous calls an hour per IP.
@MainActor @Observable
final class Updater {
    nonisolated static let repo = "popshia/Sleeve"
    static let skipKey = "skippedVersion"
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    struct Release: Identifiable {
        var version: String
        var id: String { version }
        var page: URL { URL(string: "https://github.com/\(Updater.repo)/releases/tag/v\(version)")! }
        var signature: URL { dmg.appendingPathExtension("sig") }
        var dmg: URL { URL(string: "https://github.com/\(Updater.repo)/releases/download/v\(version)/Sleeve-\(version).dmg")! }
    }

    var available: Release?  // presents the update sheet
    var update: Release?     // a newer release found by the last check, for Settings → About's Install Update
    var status: String?      // last check's result, for Settings
    var checking = false
    var installing: String?  // progress text while updating
    var releases: [PastRelease] = []  // newest first, for the About page
    var historyError: String?

    /// The releases feed, always fetched fresh: release notes can be edited after a release.
    static var feedRequest: URLRequest {
        URLRequest(url: URL(string: "https://github.com/\(repo)/releases.atom")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
    }

    /// The release history for the About page, without the update prompt a check can bring up.
    func loadReleases() async {
        do {
            let (data, _) = try await URLSession.shared.data(for: Self.feedRequest)
            releases = ReleaseFeed.parse(data).map { PastRelease(version: $0.version, date: $0.date, html: $0.html) }
            historyError = releases.isEmpty ? String(localized: "No releases found.") : nil
            // a release out since the last check: About offers Install Update for it
            if let latest = releases.first, Self.current.compare(latest.version, options: .numeric) == .orderedAscending {
                update = Release(version: latest.version)
                status = String(localized: "Sleeve \(latest.version) is available.")
            }
        } catch {
            historyError = error.localizedDescription
        }
    }
    private var checkedAtLaunch = false

    /// Once per launch, not every time the main window reopens.
    func checkAtLaunch() async {
        guard !checkedAtLaunch else { return }
        checkedAtLaunch = true
        await check(userInitiated: false)
    }

    /// At launch a newer version brings up the update sheet unless it was skipped, and errors are silent.
    /// A check from Settings always reports, and offers Install Update there instead of the sheet.
    func check(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let (data, _) = try await URLSession.shared.data(for: Self.feedRequest)
            let feed = ReleaseFeed.parse(data)
            releases = feed.map { PastRelease(version: $0.version, date: $0.date, html: $0.html) }
            guard let latest = feed.first else { status = String(localized: "No releases found."); return }
            let newer = Self.current.compare(latest.version, options: .numeric) == .orderedAscending
            if !newer {
                update = nil
                status = String(localized: "Sleeve \(Self.current) is the latest version.")
            } else {
                update = Release(version: latest.version)
                if userInitiated {
                    status = String(localized: "Sleeve \(latest.version) is available.")
                } else if UserDefaults.standard.string(forKey: Self.skipKey) != latest.version {
                    status = String(localized: "Sleeve \(latest.version) is available.")
                    available = update
                }
            }
        } catch {
            status = String(localized: "Couldn't check for updates: \(error.localizedDescription)")
        }
    }

    func skip(_ r: Release) {
        UserDefaults.standard.set(r.version, forKey: Self.skipKey)
        available = nil
    }

    /// Downloads and mounts the dmg, stages the new app, then quits; a helper swaps it in and reopens it.
    func install(_ r: Release) async {
        guard !Demo.on else { return }
        let app = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(r.page)  // can't replace it ourselves: let the user download it
            return
        }
        do {
            installing = String(localized: "Downloading Sleeve \(r.version)…")
            let (file, response) = try await URLSession.shared.download(from: r.dmg)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError(String(localized: "The download for \(r.version) isn't there.")) }
            if let key = Self.publicKey {
                let (signature, answer) = try await URLSession.shared.data(from: r.signature)
                guard (answer as? HTTPURLResponse)?.statusCode == 200,
                      Self.isSigned(try Data(contentsOf: file), signature: signature, key: key) else {
                    throw UpdateError(String(localized: "The download isn't signed by Sleeve's developer, so it wasn't installed."))
                }
            }
            installing = String(localized: "Installing…")
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("SleeveUpdate-\(UUID().uuidString)")
            let mount = work.appendingPathComponent("mount"), staged = work.appendingPathComponent("Sleeve.app")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            try await run("/usr/bin/hdiutil", "attach", file.path, "-nobrowse", "-readonly", "-mountpoint", mount.path)
            defer { Task { try? await run("/usr/bin/hdiutil", "detach", mount.path, "-quiet") } }
            try await run("/usr/bin/ditto", mount.appendingPathComponent("Sleeve.app").path, staged.path)
            let version = Bundle(url: staged)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            guard version == r.version else { throw UpdateError(String(localized: "The downloaded app is version \(version ?? "?"), not \(r.version).")) }
            try? await run("/usr/bin/hdiutil", "detach", mount.path, "-quiet")

            // installed under the new name, so an older ReTag.app becomes Sleeve.app, unless another app has that name
            var target = app.deletingLastPathComponent().appendingPathComponent("Sleeve.app")
            if let there = Bundle(url: target), there.bundleIdentifier != Bundle.main.bundleIdentifier { target = app }
            try Self.relauncher(pid: ProcessInfo.processInfo.processIdentifier, old: app, staged: staged, target: target).run()
            available = nil  // AppKit won't quit while the sheet is up
            try? await Task.sleep(for: .milliseconds(400))
            NSApp.terminate(nil)
        } catch {
            installing = nil
            status = String(localized: "Update failed: \(error.localizedDescription)")
            available = nil
        }
    }

    /// The key updates are signed with (scripts/signing.swift). Nil in builds made before there was one: those can't check.
    static var publicKey: String? {
        (Bundle.main.object(forInfoDictionaryKey: "SleeveUpdateKey") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    nonisolated static func isSigned(_ data: Data, signature: Data, key: String) -> Bool {
        guard let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signature = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return key.isValidSignature(signature, for: data)
    }

    /// ReTag 3.3.5 and older install updates as ReTag.app. Renames that bundle to Sleeve.app and starts a helper
    /// that reopens it from there, with the same arguments, once this process quits. Returns false when there is
    /// nothing to rename (or it can't be renamed, e.g. a read-only or translocated copy), and the launch goes on.
    nonisolated static func renameLegacyBundle() -> Bool {
        let fm = FileManager.default, app = Bundle.main.bundleURL
        let target = app.deletingLastPathComponent().appendingPathComponent("Sleeve.app")
        guard app.lastPathComponent.lowercased() == "retag.app", !fm.fileExists(atPath: target.path),
              (try? fm.moveItem(at: app, to: target)) != nil else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", #"pid=$1 app=$2; shift 2; while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$app" --args "$@""#,
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", target.path] + CommandLine.arguments.dropFirst()
        do { try p.run() } catch {
            try? fm.moveItem(at: target, to: app)  // keep running from where we are
            return false
        }
        return true
    }

    /// A helper that outlives Sleeve: it waits for this process to quit, swaps the new bundle in and opens it.
    /// The old copy is only deleted once the new one is in place, and put back when the swap fails, so the app always
    /// comes back. It logs to update.log in Sleeve's support folder.
    /// `log` and `open` are for tests.
    nonisolated static func relauncher(pid: Int32, old: URL, staged: URL, target: URL, log: URL? = nil, open: String = "/usr/bin/open") throws -> Process {
        let script = #"""
        echo "$(date -u +%FT%TZ) waiting for $0 to quit"
        while kill -0 "$0" 2>/dev/null; do sleep 0.2; done
        rm -rf "$3.new" "$3.old"
        # next to the old copy first: from another disk this is the step that takes time and can fail
        if ! mv "$2" "$3.new"; then rm -rf "$3.new"; echo "couldn't copy the new version"
        elif [ -e "$3" ] && ! mv "$3" "$3.old"; then rm -rf "$3.new"; echo "couldn't move $3 aside"
        elif ! mv "$3.new" "$3"; then [ -e "$3.old" ] && mv "$3.old" "$3"; rm -rf "$3.new"; echo "couldn't replace $3"
        else rm -rf "$3.old"; [ "$1" = "$3" ] || rm -rf "$1"; echo "installed $3"; fi
        for app in "$3" "$1" "$2"; do
          [ -d "$app" ] || continue
          for try in 1 2 3; do "$4" "$app" && { echo "opened $app"; exit 0; }; sleep 1; done
        done
        echo "couldn't open Sleeve"
        """#
        let log = try log ?? {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sleeve")
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            return support.appendingPathComponent("update.log")
        }()
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "\(pid)", old.path, staged.path, target.path, open]
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        return p
    }

    private func run(_ tool: String, _ args: String...) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        await withCheckedContinuation { c in DispatchQueue.global().async { p.waitUntilExit(); c.resume() } }
        guard p.terminationStatus == 0 else { throw UpdateError(String(localized: "\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)).")) }
    }
}

struct UpdateError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The entries of a GitHub releases Atom feed, newest first: each tag's version, date and notes.
private final class ReleaseFeed: NSObject, XMLParserDelegate {
    var entries: [(version: String, date: Date?, html: String)] = []
    private var version: String?, date: Date?, html = "", text = ""
    private var inEntry = false, inContent = false

    static func parse(_ data: Data) -> [(version: String, date: Date?, html: String)] {
        let feed = ReleaseFeed()
        let parser = XMLParser(data: data)
        parser.delegate = feed
        parser.parse()
        return feed.entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "entry" { inEntry = true; version = nil; date = nil; html = "" }
        if inEntry, name == "link", let href = attributes["href"], let r = href.range(of: "/releases/tag/v") {
            version = String(href[r.upperBound...])
        }
        if inEntry, name == "content" { inContent = true }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inContent { html += string } else { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "content" { inContent = false }
        if inEntry, name == "updated" { date = ISO8601DateFormatter().date(from: text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if name == "entry" {
            inEntry = false
            if let version { entries.append((version, date, html)) }
        }
    }
}

/// A past release for the About page's history: its list items as plain lines.
struct PastRelease: Identifiable {
    var version: String
    var date: Date?
    var changes: [String]
    var id: String { version }

    init(version: String, date: Date?, html: String) {
        self.version = version
        self.date = date
        let decode = { (s: String) in
            s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let items = html.components(separatedBy: "<li>").dropFirst().map { decode($0.components(separatedBy: "</li>")[0]) }
        changes = items.isEmpty ? [decode(html)].filter { !$0.isEmpty } : items
    }
}

/// Shown when a newer release is out: its notes, and the choice to update, wait, or skip that version.
struct UpdateSheet: View {
    @Environment(Updater.self) private var updater
    @Environment(Engine.self) private var engine
    var release: Updater.Release

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sleeve \(release.version) is available").font(.app(.title3).bold())
                    Text("You have \(Updater.current). Your settings and review list are kept.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("What's new").font(.app(.headline))
                ScrollView {
                    // every release since the installed one, so skipping versions doesn't hide their changes
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(updater.releases.filter { Updater.current.compare($0.version, options: .numeric) == .orderedAscending }) {
                            ReleaseNotes(release: $0)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 80, maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                .card(cornerRadius: 10)
            }
            if let installing = updater.installing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(installing).foregroundStyle(.secondary) }
            } else if engine.busy {
                Text(engine.running ? "Stop the current run to update." : "Wait for the write to Music to finish to update.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Skip This Version") { updater.skip(release) }
                Spacer()
                Button("Later") { updater.available = nil }.keyboardShortcut(.cancelAction)
                Button("Update") { Task { await updater.install(release) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(engine.busy || updater.installing != nil)
            }
            .disabled(updater.installing != nil)
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// One release's version, date and changes, as the update prompt and the About page list them.
struct ReleaseNotes: View {
    var release: PastRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(release.version).font(.app(.body).weight(.semibold).monospacedDigit())
                if release.version == Updater.current { Badge(text: "Installed", color: .green) }
                Spacer(minLength: 0)
                if let d = release.date { Text(d.formatted(date: .abbreviated, time: .omitted)).font(.app(.caption)).foregroundStyle(.secondary) }
            }
            ForEach(release.changes, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "•").foregroundStyle(.secondary)
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                .font(.app(.callout))
            }
        }
    }
}
