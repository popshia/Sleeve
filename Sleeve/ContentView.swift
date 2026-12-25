import SleeveCore
import SwiftUI
import UniformTypeIdentifiers

enum Pane: String, Hashable { case overview, albums, artists, splits, history }

/// Inflected text ("1 track", "2 tracks") as a plain string. Dialog titles and buttons, menu items and alerts
/// show `^[…](inflect: true)` as typed, so they get this instead of the localized key.
func plain(_ text: AttributedString) -> String { String(text.characters) }

/// What the Deck's stat chips count.
enum AlbumFilter {
    case review, written

    /// What a chip counts, shown on hover.
    var detail: String {
        switch self {
        case .review: String(localized: "Albums with new names waiting for you to write them or keep the current names")
        case .written: String(localized: "Albums whose new names were written to Music")
        }
    }

    func matches(_ r: AlbumRecord, inReview: Set<AlbumKey>) -> Bool {
        switch self {
        case .review: inReview.contains(r.key)
        case .written: r.written
        }
    }
}

/// Review's language filter: an AlbumOrigin raw value, or "" for every language. The Deck's language bar sets it.
let albumsLanguageKey = "albumsLanguage"

/// Which store an album's names come from: Review's language picker and the Deck's language bar.
enum AlbumOrigin: String {
    case jp, tw, en, other, notFound

    var label: String {
        switch self {
        case .jp: String(localized: "Japanese")
        case .tw: String(localized: "Chinese")
        case .en: String(localized: "English")
        case .other: String(localized: "Other languages")
        case .notFound: String(localized: "Not found in Apple Music")
        }
    }

}

extension Region {
    var color: Color {
        switch self {
        case .jp: Theme.jp
        case .tw: Theme.tw
        case .en: Theme.en
        }
    }
}

extension AlbumRecord {
    var origin: AlbumOrigin {
        if status == .notFound { return .notFound }
        if status == .notJPTW { return .other }
        if let region { return switch region { case .jp: .jp; case .tw: .tw; case .en: .en } }
        // names already in Japanese or Chinese are skipped before the region is worked out: kana means Japanese
        let text = key.album + key.albumArtist + displayArtist
        if Matcher.has(text, Matcher.kana) { return .jp }
        if Matcher.has(text, [0x3400...0x4DBF, 0x4E00...0x9FFF]) { return .tw }
        return .other
    }
}

struct ContentView: View {
    @Environment(Engine.self) private var engine
    @Environment(Updater.self) private var updater
    @AppStorage("lastPane") private var lastPane = Pane.overview  // reopens where you left off
    @AppStorage(Pref.onboarded) private var onboarded = false
    @AppStorage(Pref.checkUpdates) private var checkUpdates = true
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropping = false
    @State private var backdrop: URL?  // the cover the background is tinted from
    var pane: Binding<Pane?> { Binding(get: { lastPane }, set: { if let p = $0 { lastPane = p } }) }

    /// The bars at the bottom slide in, or only fade with Reduce Motion on.
    var barTransition: AnyTransition { reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity) }

    /// Puts the last change on the window's Edit → Undo, next to any typing there.
    func registerUndo() {
        undoManager?.removeAllActions(withTarget: engine)
        guard let b = engine.lastChange else { return }
        undoManager?.registerUndo(withTarget: engine) { e in
            MainActor.assumeIsolated {
                guard !e.busy else {  // not now, but not lost either
                    NSSound.beep()
                    DispatchQueue.main.async { registerUndo() }
                    return
                }
                Task { await e.restore(b) }
            }
        }
        undoManager?.setActionName(UndoNotice.title(b))
    }

    var body: some View {
        @Bindable var updater = updater
        Group {
            if onboarded { main } else { OnboardingView() }
        }
        .font(.app(.body))  // text without a font of its own
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .onChange(of: engine.lastChange?.file, initial: true) { registerUndo() }
        .onChange(of: undoManager) { registerUndo() }
        .task(id: onboarded) { if onboarded && checkUpdates { await updater.checkAtLaunch() } }  // not over setup
        .sheet(item: $updater.available) { UpdateSheet(release: $0).environment(updater).environment(engine) }
        .alert(plain(AttributedString(localized: "^[\(engine.writeIssue ?? 0) album](inflect: true) didn't get the new names")),
               isPresented: Binding(get: { engine.writeIssue != nil }, set: { if !$0 { engine.writeIssue = nil } })) {
            Button("Show in Review") { lastPane = .albums }
            Button("OK", role: .cancel) { }
        } message: {
            Text("They're still in Review, marked Not written with the reason. Your backup is in History.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { engine.error != nil }, set: { if !$0 { engine.error = nil; engine.accessDenied = false } })) {
            if engine.accessDenied {
                Button("Open System Settings") { MusicAccess.openSettings() }
            }
            Button("OK", role: .cancel) { }
        } message: {
            Text(engine.error ?? "")
        }
    }

    var main: some View {
        NavigationSplitView {
            List(selection: pane) {
                SidebarRow(title: "Deck", icon: "opticaldisc").tag(Pane.overview)
                Section {
                    SidebarRow(title: "Review", icon: "square.stack", count: engine.review.count).tag(Pane.albums)
                    SidebarRow(title: "Duplicate artists", icon: "person.2", count: engine.openArtistGroups.count).tag(Pane.artists)
                    SidebarRow(title: "Split albums", icon: "square.split.2x1", count: engine.splits.count).tag(Pane.splits)
                    SidebarRow(title: "History", icon: "clock.arrow.circlepath").tag(Pane.history)
                } header: {
                    Text("Library").font(.app(.subheadline).weight(.semibold))
                }
            }
            .environment(\.sidebarRowSize, TextSize.current == .small ? .medium : .large)  // taller rows for bigger text
            .navigationSplitViewColumnWidth(min: TextSize.of(180), ideal: TextSize.of(200))
        } detail: {
            Group {
                switch lastPane {
                case .overview: OverviewView(pane: pane)
                case .albums: AlbumListView()
                case .artists: ArtistsView()
                case .splits: SplitsView()
                case .history: HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // as a background it runs under the title bar while the content stays below it
            // a write moves through albums every moment: the background keeps the cover it had when the write began
            .background(AmbientBackground(artwork: lastPane == .overview ? backdrop : nil))  // the cover glows on the Deck only
            .onChange(of: (engine.current ?? engine.results.last(where: { $0.artwork != nil }))?.artworkURL(size: 300), initial: true) { _, url in
                if !engine.writing || backdrop == nil { backdrop = url }
            }
            .onChange(of: engine.writing) { _, on in
                if !on { backdrop = (engine.current ?? engine.results.last(where: { $0.artwork != nil }))?.artworkURL(size: 300) }
            }
            .transparentToolbar()
            // the Deck has its own progress; every other page gets this bar while Music is being changed
            .overlay(alignment: .bottom) {
                if let p = engine.progress, lastPane != .overview {
                    WriteBar(progress: p).padding(20).transition(barTransition)
                } else if let b = engine.undoable, !engine.busy {
                    UndoNotice(backup: b).padding(20).transition(barTransition)
                }
            }
            .animation(.easeOut(duration: 0.2), value: engine.progress == nil)
            .animation(.easeOut(duration: 0.2), value: engine.undoable?.file)
        }
        // songs and albums dragged from Music: Sleeve checks just their albums
        .onDrop(of: [.musicItems, .musicPlaylistItems], isTargeted: $dropping) { _ in
            guard !engine.busy else { return false }
            lastPane = .overview  // the Deck shows the check
            engine.fixDropped()
            return true
        }
        .overlay { if dropping { DropOverlay(busy: engine.busy, writing: engine.writing).allowsHitTesting(false) } }
        .animation(.easeOut(duration: 0.15), value: dropping)
    }
}

extension UTType {
    /// What Music puts on the pasteboard when you drag songs, albums or playlists (declared in Info.plist).
    static let musicItems = UTType(importedAs: "com.apple.Music.Oidl")
    /// The same from inside a playlist, such as Favourite Songs.
    static let musicPlaylistItems = UTType(importedAs: "com.apple.Music.Ospc")
}

/// Covers the window while songs from Music are dragged over it.
struct DropOverlay: View {
    var busy: Bool
    var writing = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(.black.opacity(0.35)).ignoresSafeArea()  // blurs the Deck so the message reads
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(busy ? Color.secondary : Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                .padding(16)
            VStack(spacing: 10) {
                Image(systemName: busy ? "hourglass" : "arrow.down.circle.fill")
                    .font(.app(size: 44)).foregroundStyle(busy ? Color.secondary : Theme.accent)
                Text(!busy ? "Drop to fix these songs" : writing ? "Sleeve is writing to Music" : "Sleeve is checking songs").font(.app(.title2).bold())
                Text(busy ? "Drop them again when it's done." : "Sleeve checks the album each song is on, using your Mode and Sources language settings.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(28)
            .frame(maxWidth: 400)
            .glassPanel(cornerRadius: 18)
            .padding(40)
        }
        .transition(.opacity)
    }
}

// Status and field names as the app shows them.
extension Field {
    var localizedLabel: String {
        switch self {
        case .name: String(localized: "Title")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        case .albumArtist: String(localized: "Album artist")
        }
    }
}

extension AlbumStatus {
    var localizedLabel: String {
        switch self {
        case .change: String(localized: "Change")
        case .partial: String(localized: "Partial")
        case .noChange: String(localized: "Already fine")
        case .notJPTW: String(localized: "Other language")
        case .notFound: String(localized: "Not found")
        case .disabledRegion: String(localized: "Region off")
        case .notInStore: String(localized: "Not in store")
        case .lookupFailed: String(localized: "Not checked")
        }
    }
}

/// After a write, merge or rename: what changed, and Undo, which restores it as History would. Goes after 10 seconds.
struct UndoNotice: View {
    @Environment(Engine.self) private var engine
    var backup: Backup

    static func title(_ backup: Backup) -> String {
        let n = backup.after.count - (backup.failed?.count ?? 0)
        return switch backup.kind {
        case "merge": plain(AttributedString(localized: "Merged ^[\(n) song](inflect: true)"))
        case "rename": plain(AttributedString(localized: "Renamed ^[\(n) song](inflect: true)"))
        default: plain(AttributedString(localized: "Wrote new names to ^[\(n) song](inflect: true)"))
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.app(.title3))
            Text(Self.title(backup)).font(.app(.callout).weight(.semibold)).monospacedDigit()
            Spacer(minLength: 12)
            Button("Undo") {
                engine.undoable = nil
                Task { await engine.restore(backup) }
            }
            .glassButton()
            .help("Put back the names these songs had before. History keeps this change too.")
            Button { engine.undoable = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 520)
        .glassPanel(cornerRadius: 14)
        .task(id: backup.file) {
            try? await Task.sleep(for: .seconds(10))
            if engine.undoable?.file == backup.file { engine.undoable = nil }
        }
    }
}

/// What a write, merge or restore is doing: the album it has reached, how many songs are done, and Stop.
struct WriteBar: View {
    @Environment(Engine.self) private var engine
    var progress: WriteProgress

    var body: some View {
        HStack(spacing: 12) {
            Sleeve(artwork: progress.album?.artworkURL(size: 120), size: 40)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    ProgressView().controlSize(.mini)
                    Text(progress.title).font(.app(.callout).weight(.semibold))
                    Spacer(minLength: 12)
                    Text("\(progress.done) of \(progress.total) songs").font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(WriteBar.detail(progress)).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).tint(Theme.accent)
            }
            .accessibilityElement(children: .combine)
            StopWriteButton()
        }
        .padding(12)
        .frame(maxWidth: 560)
        .glassPanel(cornerRadius: 14)
    }

    static func detail(_ p: WriteProgress) -> String {
        return p.album.map { "\($0.key.album) · \($0.displayArtist)" } ?? String(localized: "Getting ready…")
    }
}

struct StopWriteButton: View {
    @Environment(Engine.self) private var engine
    var body: some View {
        Button(engine.writeStopping ? "Stopping…" : "Stop") { engine.stopWriting() }
            .glassButton().disabled(engine.writeStopping)
            .help("Stop after the album that's being written (⌘.). What's written stays and is in History.")
    }
}

/// A sidebar row whose text follows Settings → Text size: a List's own rows keep the system's size, so the
/// title and count are set here on the Text itself.
struct SidebarRow: View {
    var title: LocalizedStringKey
    var icon: String
    var count = 0
    var body: some View {
        Label { Text(title).font(.app(.body)) } icon: { Image(systemName: icon) }
            .badge(count > 0 ? Text("\(count)").font(.app(.callout)) : nil)
    }
}
