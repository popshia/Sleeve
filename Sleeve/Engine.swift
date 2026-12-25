import AppKit
import CoreServices
import Foundation
import SleeveCore
import ServiceManagement
@preconcurrency import UserNotifications

/// Observable property by property: a progress step redraws only the views that show progress.
@MainActor @Observable
final class Engine {
    enum Mode: Equatable {
        case newOnly, full
        case songs(Set<String>)  // songs dropped from Music; their whole albums are checked
    }

    // live run
    var running = false
    var stopping = false
    var phase = String(localized: "Ready")
    var current: AlbumRecord?
    var done = 0
    var total = 0
    var startedAt: Date?
    var results: [AlbumRecord] = []  // last run
    var error: String? { didSet { if let error { log("alert: \(error)") } } }
    var accessDenied = false             // the error is missing Music access; the alert offers System Settings
    var writing = false                  // a write, merge or restore is changing Music
    var writeStopping = false            // Stop was pressed: the write ends after the album it is on
    var backgroundIssue: String?         // why the last background check failed, shown on the Deck instead of an alert
    var unanswered = 0                   // albums of the last run the catalog couldn't look up; the next run tries them again
    var progress: WriteProgress?         // where that write is, for the progress bar
    /// One thing at a time touches Music: no run during a write, no write during a run or another write.
    var busy: Bool { running || writing || checkingSplits || checkingArtists || planning }
    var planning = false  // reading Music to say what Keep would rename
    var searchingAgain = false  // Search Again, from reading Music until its run ends (not in busy: its run must start)
    /// Albums Music shows more than once, from the last split album check; saved, so the list outlives a relaunch.
    var splits: [[AlbumRecord]] = []
    var splitsChecked: Date?
    var checkingSplits = false
    /// Artists with names in more than one language, from the last artist check, and the names you chose to keep.
    var artistGroups: [ArtistGroup] = []
    var artistPhotos: [Int: URL] = [:]  // artist ID -> picture, filled as Duplicate artists shows them
    var artistChoices: [ArtistChoice] = []
    var artistsChecked: Date?
    var checkingArtists = false
    var keepNames: [String: String] { ArtistNames.map(artistChoices) }
    /// Groups that still need you: no name kept yet, or songs left under another name.
    var openArtistGroups: [ArtistGroup] {
        artistGroups.filter { g in
            guard let keep = artistChoices.first(where: { g.names.contains($0.keep) })?.keep else { return true }
            return g.names.contains { $0 != keep && (g.songs[$0] ?? 0) > 0 }
        }
    }
    // persisted
    var review: [AlbumRecord] = []  // changes waiting for a human
    var history: [Backup] = []
    var lastRun: Date?
    var lastCounts: [Int] = []  // albums checked, with changes, songs written; formatted when shown so it follows the language
    var lastStopped = false             // the last run was stopped before the end
    /// Albums whose last write didn't stick, and why. They wait in Review, marked Not written.
    var failures: [AlbumKey: String] = [:]
    /// Set after a write with albums that didn't stick: how many, for the alert that offers to show them.
    var writeIssue: Int?
    var lastWrite: [String: String] = [:]
    var apart: [[AlbumKey]] = []  // "Keep Separate" on Split albums: not listed together again
    var kept: [AlbumRecord] = []  // "Keep current names": not suggested again, but can still be written
    /// Albums the catalog didn't find, and when: their songs aren't marked seen, so Run looks again once a week.
    var missed: [Missed] = []
    struct Missed: Codable { var record: AlbumRecord; var checked: Date }
    static let retryAfter: TimeInterval = 7 * 24 * 3600
    /// Albums you removed from the not-found list, by name: never listed there again, even after Check every song.
    private var dismissed: Set<AlbumKey> = []

    /// Stops looking for an album the catalog didn't find: its songs count as checked, like any found album's.
    func dismissMissed(_ key: AlbumKey) {
        guard let i = missed.firstIndex(where: { $0.record.key == key }) else { return }
        seen.formUnion(missed.remove(at: i).record.memberIDs)
        dismissed.insert(key)
        save(missed, "missed.json"); save(seen, "seen.json"); save(dismissed, "dismissed.json")
        share()
    }

    // MARK: shared with your other Macs

    /// What every Mac decided, as of the last sync, with this Mac's decisions since. `kept` holds this Mac's records
    /// of the kept albums, with its own song IDs.
    private var shared = SharedMemory()
    private var keptKeys: Set<AlbumKey> = []  // kept's albums at the last save, to share only what changed
    private var syncing: Task<Void, Never>?
    private var syncAgain = false
    private var syncProblem = ""

    /// Dates this Mac's new decisions, saves them and brings the shared file up to date.
    func share() {
        var now = shared
        now.dismissed = dismissed
        now.artists = artistChoices
        let keys = Set(kept.map(\.key))
        now.kept = now.kept.union(keys.subtracting(keptKeys)).subtracting(keptKeys.subtracting(keys))
        keptKeys = keys
        let next = now.stamped(since: shared, at: Date())
        guard next != shared else { return }
        shared = next
        save(shared, "shared.json")
        syncShared()
    }

    /// Merges with what other Macs decided. The file is read and written off the main thread: iCloud Drive may have
    /// to download it first.
    func syncShared() {
        guard let file = paths.shared else { return }
        guard syncing == nil else { syncAgain = true; return }
        let local = shared, joining = !defaults.bool(forKey: Pref.sharedJoined)
        syncing = Task {
            let result = await Task.detached { Result { try SharedFile.sync(file, local: local, joining: joining) } }.value
            syncing = nil
            switch result {
            case .success(let next):
                defaults.set(true, forKey: Pref.sharedJoined)
                syncProblem = ""
                let all = next.merged(with: shared)  // with anything decided here meanwhile
                if all != next && shared != local { syncAgain = true }
                if all != shared { apply(all) }
            case .failure(let error):  // never written over: it may hold another Mac's decisions
                if syncProblem != "\(error)" { log("iCloud Drive: not sharing \(file.path) for now: \(error)") }
                syncProblem = "\(error)"
            }
            if syncAgain { syncAgain = false; syncShared() }
        }
    }

    func apply(_ s: SharedMemory) {
        let artistsChanged = s.artists != artistChoices, before = shared
        shared = s
        dismissed = s.dismissed
        artistChoices = s.artists
        // removed on another Mac: off the list here too
        for m in missed where dismissed.contains(m.record.key) { seen.formUnion(m.record.memberIDs) }
        missed.removeAll { dismissed.contains($0.record.key) }
        // kept on another Mac: out of Review here too; forgotten there: back in Review
        let keep = review.filter { s.kept.contains($0.key) && !before.kept.contains($0.key) }
        let back = kept.filter { before.kept.contains($0.key) && !s.kept.contains($0.key) }
        review.removeAll { r in keep.contains { $0.key == r.key } }
        kept.removeAll { r in back.contains { $0.key == r.key } }
        kept += keep
        review += back.filter { b in !b.written && !b.changes.isEmpty && !review.contains { $0.key == b.key } }
        keptKeys = Set(kept.map(\.key))
        save(shared, "shared.json"); save(review, "review.json"); save(kept, "kept.json")
        save(dismissed, "dismissed.json"); save(missed, "missed.json"); save(seen, "seen.json"); save(artistChoices, "artists.json")
        if artistsChanged { settleKeptNames() }
    }

    /// Saves `kept` and shares the albums added to it or taken out.
    func saveKept() {
        save(kept, "kept.json")
        share()
    }

    /// The last write, merge or rename, for the Undo notice it brings up.
    var undoable: Backup?
    /// The same change after its notice has gone, for Edit → Undo.
    var lastChange: Backup?
    var missingSources: [String] = []   // sources Music no longer has, as of the last run
    var recheck = false                 // settings changed since songs were checked: Run looks at every song
    var upToDate: Date?                 // when Run last found no new songs, so the last run's results stay

    var lastSummary: String {
        guard lastCounts.count == 3 else { return "" }
        return String(AttributedString(localized: "^[\(lastCounts[0]) album](inflect: true) checked · \(lastCounts[1]) with changes · ^[\(lastCounts[2]) song](inflect: true) written").characters)
    }
    /// The same counts one per line, for the narrow menu bar menu.
    var lastSummaryLines: [String] {
        guard lastCounts.count == 3 else { return [] }
        return [String(AttributedString(localized: "^[\(lastCounts[0]) album](inflect: true) checked").characters),
                String(localized: "\(lastCounts[1]) with changes"),
                String(AttributedString(localized: "^[\(lastCounts[2]) song](inflect: true) written").characters)]
    }

    private var task: Task<Void, Never>?
    var tracksByID: [String: LocalTrack] = [:]
    var seen: Set<String> = []
    private var schedule: Timer?
    private var watcher: FSEventStreamRef?
    private var changedSince: Date?   // the library's first change that hasn't been looked at
    var settle: Timer?        // waits until the library has been quiet
    var stopFile: URL?        // ends the write that's running
    private var rules = ""
    let defaults = UserDefaults.standard

    private let paths: Paths
    let music: any MusicLibrary
    let catalog: Catalog
    var support: URL { paths.support }
    var sharesMemory: Bool { paths.shared != nil }
    var historyDir: URL { support.appendingPathComponent("History") }

    init(paths: Paths = .live, music: any MusicLibrary = MusicBridge(), catalog: Catalog? = nil) {
        self.paths = paths
        self.music = music
        self.catalog = catalog ?? Catalog(cacheDir: paths.caches)
        Pref.register()
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        seen = load("seen.json") ?? []
        review = load("review.json") ?? []
        trimLog()
        results = load("results.json") ?? []
        kept = load("kept.json") ?? []
        keptKeys = Set(kept.map(\.key))
        splits = load("splits.json") ?? []
        apart = load("apart.json") ?? []
        missed = load("missed.json") ?? []
        dismissed = load("dismissed.json") ?? []
        // albums not found before 3.3 were marked seen and never looked at again: look again on the next Run
        let known = Set(missed.map(\.record.key))
        for r in results where r.status == .notFound && !known.contains(r.key) && !dismissed.contains(r.key) {
            missed.append(Missed(record: r, checked: .distantPast))
            seen.subtract(r.memberIDs)
        }
        if missed.count > known.count { save(missed, "missed.json"); save(seen, "seen.json") }
        splitsChecked = defaults.object(forKey: Pref.splitsChecked) as? Date
        artistGroups = load("artistGroups.json") ?? []
        artistChoices = load("artists.json") ?? []
        artistsChecked = defaults.object(forKey: Pref.artistsChecked) as? Date
        shared = load("shared.json") ?? SharedMemory(dismissed: dismissed, kept: keptKeys, artists: artistChoices)
        settleKeptNames()
        failures = Dictionary((load("failures.json") as [Failure]? ?? []).map { ($0.key, $0.reason) }, uniquingKeysWith: { a, _ in a })
        lastStopped = defaults.bool(forKey: "lastStopped")
        recheck = defaults.bool(forKey: Pref.recheck)
            || results.contains { $0.members == nil }  // saved by an older version: no iCloud status to spot songs in twice
        lastRun = defaults.object(forKey: "lastRun") as? Date
        lastCounts = defaults.array(forKey: "lastCounts") as? [Int]
            // builds before 2.1 saved an English sentence; keep its numbers
            ?? (defaults.string(forKey: "lastSummary") ?? "").matches(of: #/\d+/#).prefix(3).compactMap { Int($0.output) }
        loadHistory()
        // people updating from before setup existed already chose their settings
        if defaults.object(forKey: Pref.onboarded) == nil, lastRun != nil || !review.isEmpty || !results.isEmpty || !history.isEmpty {
            defaults.set(true, forKey: Pref.onboarded)
        }
        // clean up after earlier versions and drop albums fixed elsewhere, but don't open Music just for that
        if defaults.bool(forKey: Pref.onboarded), !review.isEmpty || !kept.isEmpty || history.contains(where: { $0.open != nil }), music.isOpen {
            Task { await settleInterrupted(); await pruneUnwritable(); await checkLibrary() }
        }
        Task { [catalog = self.catalog] in await catalog.prune() }
        rulesMayHaveChanged(since: defaults.string(forKey: Pref.checkedRules) ?? (seen.isEmpty ? currentRules : ""))
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rulesMayHaveChanged() }
        }
        applySettings()
        syncShared()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncShared() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [disk] _ in disk.sync { } }
        if !damaged.isEmpty {
            error = String(localized: "Sleeve couldn't read some of its saved lists, so they start empty. The damaged files are still in \((support.path as NSString).abbreviatingWithTildeInPath): \(damaged.formatted(.list(type: .and))).")
        }
    }

    /// What decides an album's new names. Songs already checked under other rules need another look.
    private var currentRules: String {
        "\(defaults.bool(forKey: Pref.jp)) \(defaults.bool(forKey: Pref.tw)) \(defaults.bool(forKey: Pref.en)) \(defaults.string(forKey: Pref.names) ?? "") \(defaults.bool(forKey: Pref.fixOwn))"
    }

    /// Songs checked under other rules get another look. At launch `old` is what was saved, so a change made
    /// while Sleeve was closed counts too, and so does an update that adds a language (nothing saved yet).
    private func rulesMayHaveChanged(since old: String? = nil) {
        let now = currentRules
        let changed = now != (old ?? rules)
        rules = now
        // only on a real change: every write posts didChangeNotification, which calls this again
        if defaults.string(forKey: Pref.checkedRules) != now { defaults.set(now, forKey: Pref.checkedRules) }
        guard changed else { return }
        recheck = true
        defaults.set(true, forKey: Pref.recheck)
    }

    // MARK: persistence

    private var damaged: [String] = []           // saved files that couldn't be read at launch, under their new names
    private var locked: Set<String> = []         // those that couldn't be moved aside either: never written over
    private var saveFailed = false
    /// Saves are encoded and written here, in order: a big library's lists take a moment.
    @ObservationIgnored private let disk = DispatchQueue(label: "sleeve.saves", qos: .utility)

    /// A saved list. One that can't be read is set aside, not replaced: it may hold decisions worth rescuing.
    private func load<T: Decodable>(_ name: String) -> T? {
        let file = support.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(T.self, from: Data(contentsOf: file)) } catch {
            let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
            let aside = "\(name).broken-\(stamp)"
            log("can't read \(name), moving it to \(aside): \(error)")
            do {
                try FileManager.default.moveItem(at: file, to: support.appendingPathComponent(aside))
                damaged.append(aside)
            } catch {
                log("can't move \(name) either, leaving it alone: \(error)")
                locked.insert(name)
                damaged.append(name)
            }
            return nil
        }
    }

    func save<T: Encodable>(_ value: T, _ name: String) {
        guard !locked.contains(name) else { return }
        let file = support.appendingPathComponent(name)
        disk.async { [weak self] in
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            do { try enc.encode(value).write(to: file, options: .atomic) } catch {
                Task { @MainActor in self?.saveDidFail(name, error) }
            }
        }
    }

    private func saveDidFail(_ name: String, _ reason: Error) {
        log("can't save \(name): \(reason)")
        guard !saveFailed else { return }  // one alert, not one a save
        saveFailed = true
        error = String(localized: "Sleeve can't save its lists: \(reason.localizedDescription)")
    }

    /// Waits until everything saved so far is on disk.
    func finishSaving() { disk.sync { } }

    func loadHistory() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? []
        history = files.filter { $0.pathExtension == "json" }.compactMap { f in
            do { return try dec.decode(Backup.self, from: Data(contentsOf: f)) } catch {
                log("can't read the backup \(f.lastPathComponent): \(error)")
                return nil
            }
        }.sorted { $0.date > $1.date }
        historyGroups = [:]
    }

    /// Saves a backup and shows it in History, without reading the others again.
    func keep(_ b: Backup) throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        try enc.encode(b).write(to: historyDir.appendingPathComponent(b.file), options: .atomic)
        history.removeAll { $0.file == b.file }
        history.insert(b, at: history.firstIndex { $0.date <= b.date } ?? history.count)
        historyGroups = [:]
    }

    @ObservationIgnored private var historyGroups: [String: [HistoryAlbum]] = [:]

    /// A write split into its albums, worked out once per backup. Older backups don't say which album each
    /// song belonged to: those songs are matched to the albums Sleeve knows now, then by the album name written.
    func historyAlbums(_ b: Backup) -> [HistoryAlbum] {
        if let cached = historyGroups[b.file] { return cached }
        var known: [String: AlbumRecord] = [:]
        for r in albums { for pid in r.memberIDs { known[pid] = r } }
        var byAlbum: [String: [String]] = [:]
        for pid in b.after.keys {
            let name = b.songAlbums?[pid] ?? known[pid]?.key.album ?? b.before[pid]?[.album] ?? b.after[pid]?[.album] ?? ""
            byAlbum[name, default: []].append(pid)
        }
        let groups = byAlbum.map { name, ids -> HistoryAlbum in
            let ids = ids.sorted()
            let record = ids.lazy.compactMap { known[$0] }.first
            let change = { (f: Field) -> (Field, String, String)? in
                ids.lazy.compactMap { pid in b.after[pid]?[f].map { (f, b.before[pid]?[f] ?? "", $0) } }.first
            }
            let changes = ids.map { pid in
                TrackChange(persistentID: pid, before: b.before[pid] ?? [:], after: b.after[pid] ?? [:],
                            title: b.before[pid]?[.name] ?? known[pid]?.changes.first { $0.persistentID == pid }?.title)
            }
            return HistoryAlbum(backup: b, album: name,
                                title: change(.album)?.2 ?? (name.isEmpty ? String(localized: "Other songs") : name),
                                artist: change(.albumArtist)?.2 ?? record?.displayArtist ?? "",
                                artwork: record?.artworkURL(size: 200), ids: ids,
                                changes: changes, members: record?.members,
                                failed: (b.failed ?? [:]).filter { ids.contains($0.key) })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        historyGroups[b.file] = groups
        return groups
    }

    // MARK: settings side effects

    func applySettings() {
        DockIcon.update()
        if !defaults.bool(forKey: Pref.scheduleOn) {
            schedule?.invalidate()
            schedule = nil
        } else if schedule == nil {
            if defaults.object(forKey: Pref.lastCheck) == nil { defaults.set(lastRun ?? Date(), forKey: Pref.lastCheck) }
            // looks every few minutes whether a check is due, so quitting, sleep or a closed Music only delay it
            schedule = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkSchedule() }
            }
            schedule?.fireDate = Date().addingTimeInterval(60)
        }
        defaults.bool(forKey: Pref.watchLibrary) ? startWatching() : stopWatching()
    }

    /// The next scheduled check is due.
    var checkDue: Bool {
        let hours = max(0.25, defaults.double(forKey: Pref.scheduleHours))
        return Date().timeIntervalSince(defaults.object(forKey: Pref.lastCheck) as? Date ?? .distantPast) >= hours * 3600
    }

    private func checkSchedule() {
        guard checkDue, music.isOpen else { return }
        backgroundRun(reason: String(localized: "Scheduled run"))
    }

    private var loginItem = SMAppService.mainApp.status == .enabled
    var startAtLogin: Bool {
        get { loginItem }
        set {
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { self.error = String(localized: "Start at login: \(error.localizedDescription)") }
            loginItem = SMAppService.mainApp.status == .enabled
        }
    }

    // MARK: library change detection

    /// Music rewrites its library database whenever songs are added (and on play counts, so runs only
    /// look at songs never seen before, which makes most wake-ups a cheap no-op).
    private func startWatching() {
        guard watcher == nil else { return }
        // Music keeps the library's location in its library agent's settings; the default is ~/Music/Music
        let path = (CFPreferencesCopyAppValue("library-url" as CFString, "com.apple.AMPLibraryAgent" as CFString) as? String)
            .flatMap(URL.init(string:))?.path
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Music/Music Library.musiclibrary").path
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let engine = Unmanaged<Engine>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in engine.libraryChanged() }
        }
        guard let stream = FSEventStreamCreate(nil, cb, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               60, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        watcher = stream
    }

    private func stopWatching() {
        guard let stream = watcher else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        watcher = nil
    }

    /// Waits until the library has been quiet for two minutes, but no longer than ten in all, then checks once.
    private func libraryChanged() {
        let since = changedSince ?? Date()
        changedSince = since
        lookAtLibrary(in: max(1, min(120, 600 - Date().timeIntervalSince(since))))
    }

    private func lookAtLibrary(in seconds: TimeInterval) {
        settle?.invalidate()
        settle = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.busy { self.lookAtLibrary(in: 30); return }  // later, not never
                self.changedSince = nil
                self.backgroundRun(reason: String(localized: "Library changed"))
            }
        }
    }

    func backgroundRun(reason: String) {
        guard !busy else { return }
        // talking to Music opens it: a check you didn't start waits until you open Music yourself
        guard music.isOpen else {
            log("\(reason): Music isn't open, not checking")
            return
        }
        Task {
            // Music also saves its library for play counts: read only the IDs first and stop if no song is new
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            let waiting = notDue
            if let ids = try? await music.ids(wholeLibrary ? nil : sources), ids.allSatisfy({ seen.contains($0) || waiting.contains($0) }) {
                log("\(reason): no new songs in \(wholeLibrary ? "the library" : "the sources")")
                defaults.set(Date(), forKey: Pref.lastCheck)
                backgroundIssue = nil
                return
            }
            // something else started meanwhile: a scheduled check is still due, a library change waits its turn
            if !start(.newOnly, autoWrite: Pref.backgroundWrites, background: true, reason: reason), watcher != nil { libraryChanged() }
        }
    }

    /// Songs of albums the catalog didn't find in the last week: Run leaves them until then.
    private var notDue: Set<String> {
        Set(missed.filter { Date().timeIntervalSince($0.checked) < Self.retryAfter }.flatMap(\.record.memberIDs))
    }

    /// Looks for albums the catalog didn't find again now, as if their songs had been dragged in.
    func searchAgain(_ records: [AlbumRecord]) {
        guard !busy, !searchingAgain else { return }
        let ids = Set(records.flatMap(\.memberIDs))
        searchingAgain = true
        Task {
            defer { searchingAgain = false }
            do {
                let read = try await music.tracks(nil) + music.tracks(sources)
                droppedTracks = read.filter { ids.contains($0.persistentID) }
                dropPlaylists = []
                guard !droppedTracks.isEmpty else {
                    missed.removeAll { m in records.contains { $0.key == m.record.key } }  // gone from Music
                    save(missed, "missed.json")
                    return
                }
                start(.songs(Set(droppedTracks.map(\.persistentID))))
                await task?.value
            } catch {
                report(error)
            }
        }
    }

    // MARK: runs

    var sources: [String] { Pref.sourceList }
    private var droppedTracks: [LocalTrack] = []  // the last drop, read from Music's selection
    private var dropPlaylists: [String] = []      // the playlists those songs were dragged from
    private var dropCovers: [AlbumKey: String] = [:]  // their albums' covers from Music, for albums the catalog has no cover for
    /// Where a write looks for songs: the library, the sources, and the playlists songs were last dragged from.
    var writePlaces: [String] { sources + dropPlaylists.filter { d in !sources.contains(d) } }

    /// False when something else is using Music.
    @discardableResult
    func start(_ mode: Mode, autoWrite: Bool? = nil, background: Bool = false, reason: String? = nil) -> Bool {
        guard !busy else { return false }
        let autoWrite = autoWrite ?? defaults.bool(forKey: Pref.autoWrite)
        running = true
        task = Task { await run(mode, autoWrite: autoWrite, background: background, reason: reason) }
        return true
    }

    /// The run that's going, for tests.
    func finishRun() async { await task?.value }

    /// The Run button: songs Sleeve hasn't checked yet, or every song in the sources when Check every song again is on.
    func runNow() { start(defaults.bool(forKey: Pref.ignoreCache) || recheck ? .full : .newOnly) }

    /// Songs or albums dragged from Music onto the window. The drag only carries Music's own IDs, but Music
    /// selects what you drag, so the selection says which songs they are.
    func fixDropped() {
        guard !busy else { return }
        Task {
            do {
                let picked = try await music.selection()
                guard !picked.tracks.isEmpty else {
                    error = String(localized: "Sleeve couldn't tell which songs you dragged. Select them in Music, then drag them here again.")
                    return
                }
                droppedTracks = picked.tracks
                dropPlaylists = picked.playlists
                // the Deck shows what was dropped at once, with its cover from Music
                dropCovers = await music.covers(picked.tracks, in: paths.caches)
                if let t = picked.tracks.first {
                    var cur = AlbumRecord(key: t.albumKey, displayArtist: t.albumArtist.isEmpty ? t.artist : t.albumArtist, status: .notFound)
                    cur.artwork = dropCovers[t.albumKey]
                    current = cur
                }
                start(.songs(Set(picked.tracks.map(\.persistentID))))
            } catch {
                report(error)
            }
        }
    }

    /// Appends a line to sleeve.log, which the debug report includes. Trimmed at launch to stay near 1 MB.
    func log(_ line: String) {
        let data = Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: logFile) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close()
        } else {
            try? data.write(to: logFile)
        }
    }

    var logFile: URL { support.appendingPathComponent("sleeve.log") }

    private func trimLog() {
        guard let data = try? Data(contentsOf: logFile), data.count > 1_000_000 else { return }
        try? data.suffix(500_000).write(to: logFile, options: .atomic)
    }

    /// Shows the error; missing Music access also gets the alert's Open System Settings button. A background check
    /// has nobody waiting for it: its error goes on the Deck and in a notification.
    func report(_ error: Error, background: Bool = false) {
        let text = switch (error as? URLError)?.code {
        case nil: error.localizedDescription
        case .notConnectedToInternet?, .networkConnectionLost?: String(localized: "Sleeve can't reach Apple's store. Check the internet connection and try again.")
        default: String(localized: "Apple's store didn't answer. It limits how often apps can search, so try again in a few minutes.")
        }
        log("error detail: \(error)")
        if background { reportInBackground(text); return }
        accessDenied = (error as? MusicBridge.BridgeError).map { if case .notAuthorized = $0 { true } else { false } } ?? false
        self.error = text
    }

    private func reportInBackground(_ text: String) {
        log("background check: \(text)")
        if backgroundIssue != text { notify(title: String(localized: "Background check failed"), body: text) }  // once, not every few hours
        backgroundIssue = text
    }

    /// Stops the run, or the write after the album it is on.
    func stop() {
        stopWriting()
        guard running else { return }
        stopping = true
        task?.cancel()
    }

    func run(_ mode: Mode, autoWrite: Bool, background: Bool, reason: String?) async {
        running = true; stopping = false; done = 0; total = 0; unanswered = 0; backgroundIssue = nil
        if !background { error = nil }
        if case .songs = mode {} else { current = nil; dropCovers = [:] }  // a drop already put its album on the Deck
        startedAt = Date()
        lastStopped = false
        defaults.set(false, forKey: "lastStopped")
        var toWrite: [AlbumRecord] = []  // confident albums, written at the end; in Review until then, so quitting doesn't lose them
        var changed = 0  // albums of this run with new names
        let activity = defaults.bool(forKey: Pref.keepAwake)
            ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sleeve run") : nil
        defer {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            running = false; stopping = false; current = nil
            phase = String(localized: "Ready")
        }
        do {
            syncShared()  // albums and artists kept on another Mac since
            for _ in 0..<50 where syncing != nil { try await Task.sleep(for: .milliseconds(100)) }  // iCloud Drive can be slow: go on without it
            phase = String(localized: "Reading Music library…")
            await settleInterrupted()
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            var library = try await music.tracks(nil)
            var source: [LocalTrack]
            var dropped = false
            if case .songs(let ids) = mode {
                dropped = true
                // read when they were dropped: a song in a playlist such as Favourite Songs needn't be in the library
                source = droppedTracks.filter { ids.contains($0.persistentID) }
                let known = Set(library.map(\.persistentID))
                library += source.filter { !known.contains($0.persistentID) }  // checked with the rest of its album
                guard !source.isEmpty else {
                    error = String(localized: "Sleeve couldn't tell which songs you dragged. Select them in Music, then drag them here again.")
                    return  // nothing checked: the last run's results stay
                }
            } else if wholeLibrary {
                source = library
                missingSources = []
            } else {
                let read = try await music.read(sources)
                source = read.tracks
                missingSources = read.missing
                if !sources.isEmpty && read.missing.count == sources.count {
                    let text = String(localized: "Music has none of your sources any more. They may have been renamed or deleted: choose them again under Sources.")
                    if background { reportInBackground(text) } else { error = text }
                    return
                }
            }
            let allSource = source
            if !defaults.bool(forKey: Pref.fixOwn) && !dropped {  // songs you drag in are checked anyway
                library.removeAll(where: \.isOwnFile)
                source.removeAll(where: \.isOwnFile)
                let ownOnly = { (r: AlbumRecord) in r.members.map { !$0.isEmpty && $0.allSatisfy(\.isOwnFile) } ?? false }
                review.removeAll(where: ownOnly); kept.removeAll(where: ownOnly)
            }
            tracksByID = Dictionary((library + source).map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            dropApplied(tracksByID)
            if !dropped { missed.removeAll { !$0.record.memberIDs.contains { tracksByID[$0] != nil } } }  // gone from Music
            let only = mode == .newOnly ? Set(source.map(\.persistentID)).subtracting(seen).subtracting(notDue) : nil
            let groups = Planner.groups(sourceTracks: source, libraryTracks: library, only: only)
            if mode == .newOnly && groups.isEmpty {
                // nothing new: keep the last run's results and say so rather than reporting 0 albums checked
                log("run new songs: none since the last run (\(source.count) songs in \(wholeLibrary ? "the library" : "the sources"))")
                markSeen(allSource)
                save(seen, "seen.json")
                defaults.set(Date(), forKey: Pref.lastCheck)
                if !background { upToDate = Date() }
                return
            }
            upToDate = nil
            // a drop or background check adds to the list; other runs start a new one, once the catalog answers
            var replace = mode == .full || (mode == .newOnly && !background)
            var failed: Set<String> = []  // songs of albums the catalog couldn't look up
            total = groups.count
            log("run \(dropped ? "dropped songs" : mode == .full ? "every song" : "new songs")\(background ? " in the background (\(reason ?? ""))" : ""): "
                + "\(library.count) library songs, \(source.count) to check of \(allSource.count), \(groups.count) albums"
                + (missingSources.isEmpty ? "" : ", missing sources: \(missingSources)"))
            var regions = Set<Region>()
            if defaults.bool(forKey: Pref.jp) { regions.insert(.jp) }
            if defaults.bool(forKey: Pref.tw) { regions.insert(.tw) }
            if defaults.bool(forKey: Pref.en) { regions.insert(.en) }
            var planner = Planner(catalog: catalog, lookupStores: Store.lookupCandidates, regions: regions,
                                  names: NameSource(rawValue: defaults.string(forKey: Pref.names) ?? "") ?? .taiwan)
            planner.keepNames = keepNames
            defer { defaults.set(planner.lookupStores.first, forKey: Pref.sourceStore) }  // next run tries it first

            for start in stride(from: 0, to: groups.count, by: 10) {
                try Task.checkCancellation()
                let batch = Array(groups[start..<min(start + 10, groups.count)])
                let recs = try await planner.resolve(batch) { key, artwork in
                    await MainActor.run {
                        self.phase = String(localized: "Checking \(key.album)")
                        // the Deck's record moves on once the album's cover is known, so its label and cover match
                        guard let artwork = artwork ?? self.dropCovers[key] else { return }
                        var cur = AlbumRecord(key: key, displayArtist: key.albumArtist, status: .notFound)
                        cur.artwork = artwork
                        self.current = cur
                    }
                }
                if replace { results = []; replace = false }
                for (g, var rec) in zip(batch, recs) {
                    done += 1
                    if rec.status == .lookupFailed {  // nothing learned: whatever Sleeve knew about the album stays
                        log("couldn't look up \(rec.key.album) / \(rec.key.albumArtist)")
                        failed.formUnion(rec.memberIDs)
                        unanswered += 1
                        continue
                    }
                    if rec.artwork == nil { rec.artwork = dropCovers[rec.key] }  // so the Deck stays on a dropped album the catalog doesn't have
                    // a background check revisits an album when it gains a song; a shared song means an entry from
                    // before the album or its artist was renamed
                    let ids = Set(rec.memberIDs)
                    results.removeAll { $0.key == rec.key || !ids.isDisjoint(with: $0.memberIDs) }
                    results.append(rec)
                    missed.removeAll { $0.record.key == rec.key || !ids.isDisjoint(with: $0.record.memberIDs) }
                    if rec.status == .notFound && !dismissed.contains(rec.key) { missed.append(Missed(record: rec, checked: Date())) }
                    if !rec.changes.isEmpty {
                        changed += 1
                        // albums you kept or restored stay as they are: never written behind your back
                        if autoWrite && rec.isConfident && !isKept(rec) { toWrite.append(rec) }
                        addToReview(rec)
                    } else if rec.status != .notFound {  // nothing to change any more: drop old suggestions
                        review.removeAll { $0.key == rec.key }
                        kept.removeAll { $0.key == rec.key }
                    }
                    markSeen(g.members)
                }
                seen.subtract(failed)  // the next run looks at them again
                save(seen, "seen.json")
                save(results, "results.json")
                save(missed, "missed.json")
            }
            markSeen(allSource.filter { !failed.contains($0.persistentID) })  // songs without an album, and skipped songs, are not revisited either
            if mode == .full && recheck { recheck = false; defaults.set(false, forKey: Pref.recheck) }
            finish(toWrite: toWrite, changed: changed, background: background, reason: reason)
        } catch is CancellationError {
            log("stopped after \(done) of \(total) albums")
            lastStopped = true
            defaults.set(true, forKey: "lastStopped")
            finish(toWrite: [], changed: changed, background: background, reason: reason)
        } catch {
            report(error, background: background)
            finish(toWrite: [], changed: changed, background: background, reason: reason)  // still records the run and saves what was checked
        }
    }

    private func finish(toWrite: [AlbumRecord], changed changes: Int, background: Bool, reason: String?) {
        save(seen, "seen.json")
        save(results, "results.json")
        save(missed, "missed.json")
        defaults.set(Date(), forKey: Pref.lastCheck)
        let waiting = Set(review.map(\.key)), toWrite = toWrite.filter { waiting.contains($0.key) }  // not one you kept during the run
        let checked = done  // this run's albums, not the whole list a drop or background check adds to
        Task {
            var written = 0
            if !toWrite.isEmpty { written = await write(toWrite, auto: true) }
            lastRun = Date()
            lastCounts = [checked, changes, written]  // Review's count is live on the Deck
            log("finished: \(checked) albums checked, \(changes) with changes, \(written) songs written")
            defaults.set(lastRun, forKey: "lastRun")
            defaults.set(lastCounts, forKey: "lastCounts")
            if background && (written > 0 || changes > 0) { notify(title: reason ?? "Sleeve", body: lastSummary) }
        }
    }

    func addToReview(_ rec: AlbumRecord) {
        if let i = kept.firstIndex(where: { $0.key == rec.key }) {
            // kept by you: stays kept unless the suggestion itself changed
            if kept[i].changes.map(\.after) == rec.changes.map(\.after) { kept[i] = rec; saveKept(); return }
            kept.remove(at: i)
            saveKept()
        } else if shared.kept.contains(rec.key) {  // kept on another Mac, which knew what it was suggested
            kept.append(rec)
            saveKept()
            return
        }
        failures[rec.key] = nil  // about the suggestion before this one
        review.removeAll { $0.key == rec.key }
        review.append(rec)
        save(review, "review.json")
    }

    /// Marks songs as checked, except those of albums the catalog didn't find, which Run looks at again later.
    private func markSeen(_ tracks: [LocalTrack]) {
        let waiting = Set(missed.flatMap(\.record.memberIDs))
        seen.formUnion(tracks.map(\.persistentID).filter { !waiting.contains($0) })
    }

    func isApart(_ group: [AlbumRecord]) -> Bool { apart.contains { Set($0) == Set(group.map(\.key)) } }

    /// "Keep Separate": these are different albums, so Check Library stops listing them together.
    func keepApart(_ group: [AlbumRecord]) {
        apart.append(Array(Set(group.map(\.key))).sorted { $0.album < $1.album })
        splits.removeAll(where: isApart)
        save(apart, "apart.json")
        save(splits, "splits.json")
    }

    /// Lets Check Library list these albums together again.
    func forgetApart(_ keys: [AlbumKey]) {
        apart.removeAll { $0 == keys }
        save(apart, "apart.json")
    }

    /// Drops songs, and then albums and groups, that a merge or delete settled.
    func pruneSplits(_ settled: (AlbumRecord) -> Bool = { _ in false }, gone: Set<String> = []) {
        splits = splits.compactMap { group in
            let left = group.filter { !settled($0) }.map { r in
                var r = r
                r.memberIDs.removeAll(where: gone.contains)
                r.members?.removeAll { gone.contains($0.id) }
                return r
            }.filter { !$0.memberIDs.isEmpty }
            return left.count > 1 ? left : nil
        }
        save(splits, "splits.json")
    }

    /// "Keep current names": out of Review, listed under Kept, where they can still be written.
    func dismissFromReview(_ records: [AlbumRecord]) {
        let keys = Set(records.map(\.key))
        kept.removeAll { keys.contains($0.key) }
        kept += review.filter { keys.contains($0.key) }
        review.removeAll { keys.contains($0.key) }
        save(review, "review.json")
        saveKept()
        syncFailures()
    }

    /// Takes songs Sleeve can't rename (only in playlists you follow) out of Review and Kept. They got
    /// there from earlier versions, which also read followed playlists.
    func pruneUnwritable() async {
        // only the songs asked about: songs without changes, and albums added while Music answered, stay
        let asked = Set((review + kept).flatMap { $0.changes.map(\.persistentID) })
        guard !asked.isEmpty, let ok = try? await music.writable(Array(asked)) else { return }
        let gone = asked.subtracting(ok)
        var dropped = 0
        let prune = { (list: inout [AlbumRecord]) in
            for i in list.indices {
                let before = list[i].changes.count
                list[i].changes.removeAll { gone.contains($0.persistentID) }
                dropped += before - list[i].changes.count
                list[i].memberIDs.removeAll(where: gone.contains)
                list[i].members?.removeAll { gone.contains($0.id) }
            }
            list.removeAll { $0.changes.isEmpty }
        }
        prune(&review); prune(&kept)
        guard dropped > 0 else { return }
        save(review, "review.json"); saveKept(); syncFailures()
        log("removed \(dropped) songs only in followed playlists from Review and Kept")
    }

    /// Takes albums out of Review and Kept once Music already shows their new names. They may have been
    /// written on another Mac: Music syncs the names, but each Mac keeps its own lists.
    func checkLibrary() async {
        guard !(review + kept).isEmpty, !running, !writing,
              let now = try? await music.tracks(nil) + music.tracks(writePlaces) else { return }
        dropApplied(Dictionary(now.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a }))
    }

    private func dropApplied(_ now: [String: LocalTrack]) {
        var dropped = 0
        let prune = { (list: inout [AlbumRecord]) in
            for i in list.indices {
                let before = list[i].changes.count
                list[i] = list[i].droppingApplied(now)
                dropped += before - list[i].changes.count
            }
            list.removeAll { $0.changes.isEmpty }
        }
        prune(&review); prune(&kept)
        guard dropped > 0 else { return }
        save(review, "review.json"); saveKept(); syncFailures()
        log("\(dropped) songs in Review and Kept already have their new names in Music")
    }

    struct Failure: Codable { var key: AlbumKey; var reason: String }

    /// What Music answered for a song whose new names didn't stick, in words.
    static func reason(_ result: String?) -> String {
        guard let r = result else { return String(localized: "Music didn't answer for this song.") }
        if r == "not found" { return String(localized: "Music couldn't find this song in your library or your playlists.") }
        if r == "changed" { return String(localized: "This song's names changed in Music since Sleeve checked it, so Sleeve left it alone. The next run checks it again.") }
        if r == "held" { return String(localized: "Another song of this album couldn't be written, so the whole album keeps its old names.") }
        if r == "stopped" { return String(localized: "You stopped the write before this album.") }
        if r == "stuck" { return String(localized: "The album wasn't written, and Music didn't take this song's old name back. Restore the album from History.") }
        if r.hasPrefix("error: ") { return String(localized: "Music said: \(String(r.dropFirst(7)))") }
        return String(localized: "Music took the new names but shows the old ones. It may still be syncing; try again later.")
    }

    /// Keeps failures only for albums still waiting in Review, and saves them.
    func syncFailures() {
        let waiting = Set(review.map(\.key))
        failures = failures.filter { waiting.contains($0.key) }
        save(failures.map { Failure(key: $0.key, reason: $0.value) }, "failures.json")
    }

    /// You kept this album's names and the suggestion is still the same one.
    private func isKept(_ rec: AlbumRecord) -> Bool {
        guard let mine = kept.first(where: { $0.key == rec.key }) else { return shared.kept.contains(rec.key) }  // kept on another Mac
        return mine.changes.map(\.after) == rec.changes.map(\.after)
    }

    /// Restored albums are remembered like "Keep current names": runs suggest their names again only if the
    /// suggestion changes, and Auto write leaves them alone.
    func rememberRestored(_ backup: Backup, ids: Set<String>) {
        let byAlbum = Dictionary(grouping: ids.compactMap { tracksByID[$0] }, by: \.albumKey)
        for (key, songs) in byAlbum {
            let changes = songs.compactMap { t in
                backup.after[t.persistentID].map { TrackChange(persistentID: t.persistentID, before: backup.before[t.persistentID] ?? [:], after: $0, title: t.name) }
            }
            guard !changes.isEmpty else { continue }
            var r = albums.first { $0.key == key } ?? AlbumRecord(key: key, displayArtist: key.albumArtist.isEmpty ? songs[0].artist : key.albumArtist, status: .change)
            r.changes = changes
            r.written = false
            if r.memberIDs.isEmpty { r.memberIDs = tracksByID.values.filter { $0.albumKey == key }.map(\.persistentID) }
            kept.removeAll { $0.key == key }
            kept.append(r)
            review.removeAll { $0.key == key }
        }
        saveKept()
        save(review, "review.json")
    }

    /// A song's title as the last read of the library found it.
    func songName(_ id: String) -> String? { tracksByID[id]?.name }

    /// The artist's Apple Music picture for Duplicate artists, looked up once and kept in the catalog cache.
    func loadArtistPhoto(_ src: ArtistSource) async {
        guard let id = src.artistId, artistPhotos[id] == nil, let store = src.stores.first,
              let url = await catalog.artistPhoto(id: id, store: store) else { return }
        artistPhotos[id] = url
    }

    /// Lets runs change this artist's names again.
    func forgetArtist(_ choice: ArtistChoice) {
        artistChoices.removeAll { $0 == choice }
        save(artistChoices, "artists.json")
        share()
    }

    /// Undoes "Keep current names": the albums go back to Review with the names they were suggested.
    func forgetKept(_ records: [AlbumRecord]) {
        let keys = Set(records.map(\.key))
        let back = kept.filter { keys.contains($0.key) && !$0.written && !$0.changes.isEmpty }
        kept.removeAll { keys.contains($0.key) }
        review.removeAll { keys.contains($0.key) }
        review += back
        save(review, "review.json")
        saveKept()
    }

    /// A text report for whoever helps debug Sleeve: versions, settings, what's saved, split albums with every
    /// character of their names spelled out, and the recent log.
    func debugReport() async -> String {
        var out = ["Sleeve \(Updater.current) (\(Updater.build))", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        out.append("Music " + ((try? await MusicBridge.musicVersion()) ?? "unknown"))
        out += ["", "== settings =="]
        for k in [Pref.sources, Pref.wholeLibrary, Pref.jp, Pref.tw, Pref.en, Pref.names, Pref.autoWrite, Pref.ignoreCache, Pref.fixOwn,
                  Pref.watchLibrary, Pref.scheduleOn, Pref.scheduleHours, Pref.backgroundAutoWrite,
                  Pref.sourceStore, Pref.recheck] {
            out.append("\(k) = \(defaults.object(forKey: k).map { "\($0)" } ?? "unset")")
        }
        out += ["", "== saved ==",
                "results \(results.count), to review \(review.count), kept \(kept.count), songs seen \(seen.count), backups \(history.count)",
                "last run \(lastRun.map { $0.formatted(.iso8601) } ?? "never")\(lastStopped ? " (stopped)" : ""): \(lastCounts)",
                "missing sources: \(missingSources)"]
        let spell = { (s: String) in "\"\(s)\" [\(s.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))]" }
        let groups = splits
        out += ["", "== split albums (\(groups.count)) =="]
        for g in groups {
            let dup = Planner.duplicates(g)
            out.append("collection \(g[0].collectionId ?? 0)" + (dup.map { ": same songs twice, \($0.own.count) own + \($0.appleMusic.count) Apple Music" } ?? ""))
            for r in g {
                let clouds = Dictionary(grouping: r.members ?? [], by: { $0.cloud ?? "unknown" }).mapValues(\.count)
                out.append("  album \(spell(r.key.album)) albumArtist \(spell(r.key.albumArtist)) \(r.status.rawValue) "
                           + "songs \(r.memberIDs.count) \(r.members == nil ? "(no iCloud status)" : "\(clouds)") ids \(r.memberIDs.prefix(3))")
            }
        }
        let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        out += ["", "== recent log =="] + log.split(separator: "\n", omittingEmptySubsequences: false).suffix(400).map(String.init)
        return out.joined(separator: "\n")
    }

    /// Starts the progress bar and returns what the write calls for each song it reaches.
    func progressReporter(_ kind: WriteProgress.Kind, total: Int, labels: [String: AlbumRecord]) -> @Sendable (Int, String) async -> Void {
        progress = WriteProgress(kind: kind, done: 0, total: total, album: nil)
        return { [weak self] n, pid in await self?.wrote(n, labels[pid]) }
    }

    private func wrote(_ n: Int, _ album: AlbumRecord?) {
        guard progress != nil else { return }
        progress?.done = n
        guard let album else { return }
        progress?.album = album
        if !running { current = album }  // the Deck's record shows the album being written
    }

    func endProgress() {
        progress = nil
        if !running { current = nil }
    }

    func forgetSeen() {
        seen = []
        missed = []
        dismissed = []
        save(seen, "seen.json")
        save(missed, "missed.json")
        save(dismissed, "dismissed.json")
        share()
    }

    func clearCache() async { await catalog.clearCache() }

    private func notify(title: String, body: String) {
        guard defaults.bool(forKey: Pref.notify) else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
