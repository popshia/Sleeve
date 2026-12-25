import AppKit
import CoreServices
import Foundation
import SleeveCore
import ServiceManagement
@preconcurrency import UserNotifications

/// Settings keys shared by the engine and @AppStorage in the views.
enum Pref {
    static let sources = "sources"                 // JSON array of playlist/folder names
    static let wholeLibrary = "wholeLibrary"
    static let jp = "regionJP", tw = "regionTW", en = "regionEN"
    static let autoWrite = "autoWrite"
    static let scheduleOn = "scheduleOn", scheduleHours = "scheduleHours"
    static let watchLibrary = "watchLibrary"
    static let backgroundAutoWrite = "backgroundAutoWrite"
    static let hideDock = "hideDock"
    static let keepAwake = "keepAwake"
    static let sourceStore = "sourceStore"         // the store that last found songs by their current names (learned, not chosen)
    static let names = "nameSource"                // NameSource: where new names come from
    static let ignoreCache = "ignoreCache"         // Run looks at every song in the sources, not only new ones
    static let onboarded = "onboarded"             // first-launch setup finished (not registered: unset means "decide at launch")
    static let onboardingStep = "onboardingStep"   // where setup resumes, e.g. after a relaunch for the interface language
    static let checkUpdates = "checkUpdates"
    static let notify = "notifyBackground"
    static let fixOwn = "fixOwnFiles"              // also fix songs you added yourself (uploaded, matched, imported); off by default
    static let recheck = "recheckAll"              // languages or name source changed: the next Run checks every song again
    static let checkedRules = "checkedRules"       // the rules songs were last checked under, to notice changes made while closed
    static let splitsChecked = "splitsChecked"     // when the library was last checked for split albums
    static let artistsChecked = "artistsChecked"   // when the library was last checked for artists with two names
    static let lastCheck = "lastCheck"             // when a run or background check last finished, for the schedule
    static let sharedJoined = "sharedJoined"       // this Mac's own decisions joined the ones shared through iCloud Drive

    static let defaultSources = ["Favourite Songs"]

    static func register() {
        let d = UserDefaults.standard
        // the default used to list more playlists: a Mac that runs on it keeps it
        if d.object(forKey: sources) == nil, d.bool(forKey: onboarded) || d.object(forKey: "lastRun") != nil {
            sourceList = ["Favourite Songs", "中", "日", "書單", "anime"]
        }
        UserDefaults.standard.register(defaults: [
            sources: (try? String(decoding: JSONEncoder().encode(defaultSources), as: UTF8.self)) ?? "[]",
            jp: true, tw: true, en: true, autoWrite: false, scheduleOn: false, scheduleHours: 6.0,
            watchLibrary: false, hideDock: false, keepAwake: true,
            names: NameSource.taiwan.rawValue, checkUpdates: true, notify: true,
        ])
    }

    /// Whether background checks write confident changes: as the Deck's Mode says, until it's set on its own.
    static var backgroundWrites: Bool {
        UserDefaults.standard.object(forKey: backgroundAutoWrite) as? Bool ?? UserDefaults.standard.bool(forKey: autoWrite)
    }

    static var sourceList: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data((UserDefaults.standard.string(forKey: sources) ?? "[]").utf8))) ?? [] }
        set { UserDefaults.standard.set(String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8), as: UTF8.self), forKey: sources) }
    }
}

/// The app was called ReTag, with folders named Retag: moves the old folder to the new name, once.
/// Nothing in these folders stores its own path, so the move breaks nothing.
private func renamed(_ dir: URL) -> URL {
    let fm = FileManager.default, old = dir.deletingLastPathComponent().appendingPathComponent("Retag")
    if !Demo.on, !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
    return dir
}

/// A debug build started with -SleeveDemo: its own data folder (filled by scripts/demo.py) and no access to
/// Music, so the interface can be tried on made-up albums next to the real Sleeve.
enum Demo {
    #if DEBUG
    static let on = ProcessInfo.processInfo.arguments.contains("-SleeveDemo")
    #else
    static let on = false
    #endif
}

struct Backup: Codable, Identifiable, Hashable {
    var id: String { file }
    var file: String
    var date: Date
    var playlists: [String]
    var albums: [String]
    var before: [String: [Field: String]]
    var after: [String: [Field: String]]
    var songAlbums: [String: String]? = nil  // song ID -> the album it was written as part of; missing in backups before 2.6.1
    var failed: [String: String]? = nil      // song ID -> why its new names didn't stick; missing in backups before 2.7.1
    var auto: Bool? = nil                    // written by Auto write (complete albums, clear evidence) without a review
    var kind: String? = nil                  // what made it: "merge", "rename" (an artist name), "restore", "rejoin"; nil for a write
    var open: [[String]]? = nil              // the song IDs of each album, saved before the first change; nil once Sleeve saw how the write ended
}

/// Where Sleeve keeps its data. Tests use folders of their own.
struct Paths {
    var support: URL
    var caches: URL
    /// iCloud Drive's ReTag folder, when iCloud Drive is on (never in the demo). It keeps the app's old name:
    /// Macs still running ReTag share the same file.
    var shared: URL?

    static var live: Paths {
        let fm = FileManager.default
        let drive = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return Paths(support: renamed(fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Demo.on ? "Sleeve Demo" : "Sleeve")),
                     caches: renamed(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sleeve")),
                     shared: Demo.on || !fm.fileExists(atPath: drive.path) ? nil : drive.appendingPathComponent("ReTag/memory.json"))
    }
}

/// One album's part of a write in History, which can be restored by itself.
struct HistoryAlbum: Identifiable {
    var backup: Backup
    var album: String            // the album's name when it was checked, as in Backup.albums
    var title: String            // the name it was given
    var artist: String
    var artwork: URL?
    var ids: [String]
    var changes: [TrackChange]   // every song's change, titled where Sleeve knows the song
    var members: [Member]?       // where the songs sit on the album, when Sleeve knows the album
    var failed: [String: String]  // this album's songs that didn't stick, and why
    var id: String { backup.file + "|" + album }
    /// Nil for backups from before failures were saved.
    var succeeded: Bool? { backup.failed == nil ? nil : failed.isEmpty }
}

/// Where a write to Music is: shown as a bar on every page and on the Deck.
struct WriteProgress: Equatable {
    enum Kind: String { case write, merge, restore, rename }
    var kind: Kind
    var done: Int
    var total: Int
    var album: AlbumRecord?

    var title: String {
        switch kind {
        case .write: String(localized: "Writing new names")
        case .merge: String(localized: "Giving the albums one name")
        case .restore: String(localized: "Restoring names")
        case .rename: String(localized: "Renaming artists")
        }
    }
}

extension LocalTrack {
    /// A song you added yourself: uploaded, matched or only on this Mac. Apple Music and iTunes Store songs aren't.
    /// Unknown (no iCloud Music Library) counts as not yours, so nothing is skipped by guesswork.
    var isOwnFile: Bool { cloud.map { !["subscription", "purchased"].contains($0) } ?? false }
}

extension Member {
    var isOwnFile: Bool { cloud.map { !["subscription", "purchased"].contains($0) } ?? false }
}

extension LocalTrack {
    mutating func set(_ field: Field, _ value: String) {
        switch field {
        case .name: name = value
        case .artist: artist = value
        case .album: album = value
        case .albumArtist: albumArtist = value
        }
    }
}
