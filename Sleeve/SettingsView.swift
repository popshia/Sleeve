import SleeveCore
import SwiftUI

struct SettingsView: View {
    static let tabKey = "settingsTab"
    @AppStorage(tabKey) private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            AutomationSettings().tabItem { Label("Automation", systemImage: "clock") }.tag("automation")
            AlbumSettings().tabItem { Label("Sources", systemImage: "square.stack") }.tag("albums")
            MemorySettings().tabItem { Label("Memory", systemImage: "brain") }.tag("memory")
            AdvancedSettings().tabItem { Label("Advanced", systemImage: "gearshape.2") }.tag("advanced")
            AboutSettings().tabItem { Label("About", systemImage: "info.circle") }.tag("about")
        }
        .frame(width: TextSize.of(560), height: TextSize.of(460))
        .font(.app(.body))
        .tint(Theme.accent)
    }
}

/// A settings row with a title, a line or two saying what it does, and its button on the right.
struct ActionRow<Action: View>: View {
    var title: LocalizedStringKey
    var detail: LocalizedStringKey
    @ViewBuilder var action: Action
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.app(.subheadline)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            action
        }
        .padding(.vertical, 4)
    }
}

/// Languages, whole library and the playlists and folders to check. Shown from the Deck's Sources row.
struct SourcesPanel: View {
    @Environment(Engine.self) private var engine
    var languages = true       // setup asks about languages on its own page
    var pruneMissing = false   // setup drops sources this library doesn't have (the defaults are examples)
    var showNames = false      // Settings → Sources also picks the store names come from
    @AppStorage(Pref.names) private var names = NameSource.taiwan
    @AppStorage(Pref.sources) private var sourcesJSON = "[]"
    @AppStorage(Pref.wholeLibrary) private var wholeLibrary = false
    @AppStorage(Pref.jp) private var jp = true
    @AppStorage(Pref.tw) private var tw = true
    @AppStorage(Pref.en) private var en = true
    @AppStorage(Pref.fixOwn) private var fixOwn = false
    @State private var playlists: [MusicBridge.PlaylistInfo] = []
    @State private var loadError: String?

    func key(_ s: String) -> String {
        let k = s.trimmingCharacters(in: .whitespaces).lowercased()
        return k == "favorite songs" ? "favourite songs" : k
    }

    /// The chosen sources, read from the observed setting so every row and chip redraws together.
    var selected: Set<String> {
        Set(((try? JSONDecoder().decode([String].self, from: Data(sourcesJSON.utf8))) ?? []).map(key))
    }

    func children(_ folder: MusicBridge.PlaylistInfo) -> [MusicBridge.PlaylistInfo] {
        playlists.filter { $0.parent == folder.name }
    }

    /// The folder this playlist sits in, if that folder (or one above it) is on: a run reads all of it.
    func includingFolder(_ p: MusicBridge.PlaylistInfo, _ selected: Set<String>) -> MusicBridge.PlaylistInfo? {
        var parent = playlists.first { $0.name == p.parent && $0.kind == "folderPlaylist" }
        var found: MusicBridge.PlaylistInfo?
        while let f = parent {
            if selected.contains(key(f.name)) { found = f }
            parent = playlists.first { $0.name == f.parent && $0.kind == "folderPlaylist" }
        }
        return found
    }

    /// Playlists inside a folder that a run will read: picked one by one, or all of them when the folder is on.
    func includedInside(_ folder: MusicBridge.PlaylistInfo, _ selected: Set<String>, folderOn: Bool) -> Int {
        let on = folderOn || selected.contains(key(folder.name))
        return children(folder).reduce(0) { n, child in
            child.kind == "folderPlaylist" ? n + includedInside(child, selected, folderOn: on)
                                           : n + (on || selected.contains(key(child.name)) ? 1 : 0)
        }
    }

    func toggle(_ p: MusicBridge.PlaylistInfo, _ selected: Set<String>) -> some View {
        let byFolder = includingFolder(p, selected)
        return Toggle(isOn: Binding(
            get: { byFolder != nil || selected.contains(key(p.name)) },
            set: { on in
                var list = Pref.sourceList.filter { key($0) != key(p.name) }
                if on { list.append(p.name.trimmingCharacters(in: .whitespaces)) }
                Pref.sourceList = list
                sourcesJSON = UserDefaults.standard.string(forKey: Pref.sources) ?? "[]"
            })) {
            HStack {
                Image(systemName: p.kind == "folderPlaylist" ? "folder" : "music.note.list").foregroundStyle(.secondary)
                Text(p.name.trimmingCharacters(in: .whitespaces))
                if p.kind == "folderPlaylist", case let on = includedInside(p, selected, folderOn: byFolder != nil), on > 0 {
                    Text("\(on) on").font(.app(.caption)).foregroundStyle(Theme.accentText)  // visible while the folder is collapsed
                }
                Spacer()
                Text("\(p.count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .disabled(wholeLibrary || byFolder != nil)
        .help(byFolder.map { String(localized: "Included with the folder \($0.name.trimmingCharacters(in: .whitespaces))") } ?? "")
    }

    /// A folder is a collapsed row (its own toggle selects the whole folder) with its playlists inside.
    func node(_ p: MusicBridge.PlaylistInfo, _ selected: Set<String>) -> AnyView {
        guard p.kind == "folderPlaylist" else { return AnyView(toggle(p, selected)) }
        return AnyView(DisclosureGroup {
            ForEach(children(p)) { child in node(child, selected) }
        } label: {
            toggle(p, selected)
        })
    }

    var body: some View {
        Form {
            if showNames {
                Section {
                    NamesPicker()
                } header: {
                    Text("Names")
                } footer: {
                    Text(names.detail).foregroundStyle(.secondary)
                }
            }
            if languages {
                Section("Songs to fix") {
                    Toggle("Japanese songs", isOn: $jp)
                    Toggle("Chinese songs", isOn: $tw)
                    Toggle("English songs", isOn: $en)
                    Toggle("My own upload songs", isOn: $fixOwn)
                        .help("Uploaded, matched and imported files. Off checks only Apple Music and iTunes Store songs. Needs iCloud Music Library (Sync Library) to tell them apart. Songs you drag onto Sleeve are checked anyway.")
                }
            }
            Section {
                Toggle("Whole library", isOn: $wholeLibrary)
                    .help("Check every song in your library instead of only the playlists below")
                if let loadError {
                    HStack {
                        Text("Couldn't read playlists from Music: \(loadError)").foregroundStyle(Theme.alert)
                        Spacer()
                        Button("Try Again") { Task { await load() } }
                    }
                }
                if !wholeLibrary && !engine.missingSources.isEmpty {
                    HStack {
                        Label("Music has no playlist named \(engine.missingSources.formatted(.list(type: .and))). It may have been renamed or deleted.",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Remove") {
                            let gone = Set(engine.missingSources.map(key))
                            Pref.sourceList = Pref.sourceList.filter { !gone.contains(key($0)) }
                            sourcesJSON = UserDefaults.standard.string(forKey: Pref.sources) ?? "[]"
                            engine.missingSources = []
                        }
                    }
                }
                if playlists.isEmpty && loadError == nil { ProgressView().frame(maxWidth: .infinity) }
                let selected = selected
                ForEach(playlists.filter { $0.parent.isEmpty }) { p in node(p, selected) }
            } header: {
                Text("Playlists and folders")
            } footer: {
                Text("A folder includes every playlist inside it. Library copies of an album are always updated together with the playlist copies. Playlists you follow aren't listed: Music doesn't let apps change their songs.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    func load() async {
        loadError = nil
        let all: [MusicBridge.PlaylistInfo]
        do { all = try await MusicBridge.playlists() } catch { loadError = error.localizedDescription; return }
        // playlists you follow (Apple Music's or other people's) can't be changed: leave them out, and folders left empty
        // a constant to look through: reading the list while removeAll changes it crashes the app
        let editable = all.filter { $0.kind != "subscriptionPlaylist" }
        func hasPlaylists(_ folder: MusicBridge.PlaylistInfo) -> Bool {
            editable.contains { $0.parent == folder.name && ($0.kind != "folderPlaylist" || hasPlaylists($0)) }
        }
        let shown = editable.filter { $0.kind != "folderPlaylist" || hasPlaylists($0) }
        playlists = shown
        let gone = Set(all.filter { p in !shown.contains { $0.name == p.name } }.map { key($0.name) })
        if Pref.sourceList.contains(where: { gone.contains(key($0)) }) {
            Pref.sourceList = Pref.sourceList.filter { !gone.contains(key($0)) }
            sourcesJSON = UserDefaults.standard.string(forKey: Pref.sources) ?? "[]"
        }
        if pruneMissing {
            Pref.sourceList = Pref.sourceList.filter { s in playlists.contains { key($0.name) == key(s) } }
            sourcesJSON = UserDefaults.standard.string(forKey: Pref.sources) ?? "[]"
        }
    }
}

struct GeneralSettings: View {
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.hideDock) private var hideDock = false
    @AppStorage(Pref.keepAwake) private var keepAwake = true
    @State private var language = AppLanguage.chosen

    var body: some View {
        @Bindable var look = Appearance.shared
        Form {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                    ForEach(AppTheme.allCases) { t in
                        Button { look.theme = t } label: { ThemePreview(theme: t, selected: look.theme == t) }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Theme")
            } footer: {
                Text("Colors for buttons, the record label and the language badges. Status colors stay the same: orange for albums to review, green for written. Sleeve is always dark, whatever macOS uses.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Text size", selection: $look.textSize) {
                    ForEach(TextSize.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("The size of text in Sleeve's windows.").foregroundStyle(.secondary)
            }
            Section {
                Picker("Interface language", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: language) { AppLanguage.chosen = language }
                if language.needsRelaunch {
                    ActionRow(title: "Relaunch to switch", detail: "Takes effect when Sleeve reopens.") {
                        Button("Relaunch Now") { AppLanguage.relaunch() }.disabled(engine.busy)
                    }
                }
            } header: {
                Text("Language")
            } footer: {
                Text("The language of Sleeve's own windows and menus. Song names come from the store chosen under Sources.")
                    .foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Start at login", isOn: Binding(get: { engine.startAtLogin }, set: { engine.startAtLogin = $0 }))
                Toggle("Hide Dock icon while no window is open", isOn: $hideDock)
                Toggle("Keep Mac awake while checking", isOn: $keepAwake)
            }
        }
        .formStyle(.grouped)
        .onChange(of: hideDock) { engine.applySettings() }
    }
}

struct AutomationSettings: View {
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.scheduleOn) private var scheduleOn = false
    @AppStorage(Pref.scheduleHours) private var scheduleHours = 6.0
    @AppStorage(Pref.watchLibrary) private var watchLibrary = false
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @AppStorage(Pref.backgroundAutoWrite) private var backgroundAutoWrite: Bool?  // nil: as the Deck's Mode says
    @AppStorage(Pref.notify) private var notify = true

    var body: some View {
        Form {
            Section {
                Toggle("Check when the Music library changes", isOn: $watchLibrary)
                    .help("Runs a quick check of new songs a couple of minutes after Music saves its library")
                Toggle("Check on a schedule", isOn: $scheduleOn)
                if scheduleOn {
                    Stepper("Every \(scheduleHours.formatted()) hours", value: $scheduleHours, in: 1...48, step: 1)
                }
            } header: {
                Text("When to check")
            } footer: {
                Text("Background checks only look at songs Sleeve has not seen before.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Write confident changes in background checks", isOn: Binding(get: { backgroundAutoWrite ?? autoWrite }, set: { backgroundAutoWrite = $0 }))
                Toggle("Notify me when a background check finds changes", isOn: $notify)
            } header: {
                Text("What to do")
            } footer: {
                Text("Writing follows the Deck's Mode until you change it here. Uncertain changes always wait in Review.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: scheduleOn) { engine.applySettings() }
        .onChange(of: scheduleHours) { engine.applySettings() }
        .onChange(of: watchLibrary) { engine.applySettings() }
    }
}

struct AlbumSettings: View {
    var body: some View { SourcesPanel(showNames: true) }
}

/// What Sleeve remembers you chose: albums whose names you kept (Keep current names, or restored from History)
/// and artist names you picked on Duplicate artists. Forgetting one lets runs suggest new names for it again.
struct MemorySettings: View {
    @Environment(Engine.self) private var engine
    @State private var forgetting = false

    var body: some View {
        Form {
            Section {
                if engine.kept.isEmpty {
                    Text("No albums yet").foregroundStyle(.secondary)
                }
                ForEach(engine.kept) { r in
                    HStack(spacing: 12) {
                        Sleeve(artwork: r.artworkURL(size: 80), size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.key.album).lineLimit(1)
                            Text(r.displayArtist).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("Forget") { engine.forgetKept([r]) }
                            .help("Show this album's suggested names in Review again")
                    }
                }
            } header: {
                HStack {
                    Text("Albums that keep their names")
                    Spacer()
                    if engine.kept.count > 1 {
                        Button("Forget All…") { forgetting = true }.controlSize(.small).disabled(engine.busy)
                    }
                }
            } footer: {
                Text("Albums you chose Keep current names for, or restored from History. Runs don't suggest the same names for them again, and Auto write leaves them alone.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if engine.artistChoices.isEmpty {
                    Text("No artists yet").foregroundStyle(.secondary)
                }
                ForEach(engine.artistChoices, id: \.self) { c in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.keep).lineLimit(1)
                            Text("Instead of \(c.others.joined(separator: ", "))").font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("Forget") { engine.forgetArtist(c) }
                            .help("Let runs change this artist's name again")
                    }
                }
            } header: {
                Text("Artist names")
            } footer: {
                Text("Names you chose on Duplicate artists. Runs never change them back.").foregroundStyle(.secondary)
            }
            Section {
                if engine.apart.isEmpty {
                    Text("No albums yet").foregroundStyle(.secondary)
                }
                ForEach(engine.apart, id: \.self) { keys in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.unique(keys.map(\.album))).lineLimit(1)
                            Text(Self.unique(keys.map(\.albumArtist))).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("Forget") { engine.forgetApart(keys) }
                            .help("Let Check Library list these albums together again")
                    }
                }
            } header: {
                Text("Albums kept apart")
            } footer: {
                Text("Albums you chose Keep Separate for on Split albums. Check Library doesn't list them together again.").foregroundStyle(.secondary)
            }
            if engine.sharesMemory {
                Section {
                    Text("Albums and artist names you keep, and albums you remove from Not found, are shared with Sleeve on your other Macs through iCloud Drive, in its ReTag folder (Sleeve's earlier name).")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Your other Macs")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(plain(AttributedString(localized: "Forget ^[\(engine.kept.count) album](inflect: true)?")), isPresented: $forgetting) {
            Button("Forget All", role: .destructive) { engine.forgetKept(engine.kept) }
        } message: {
            Text("Their suggested names go back to Review, on your other Macs too.")
        }
    }

    static func unique(_ names: [String]) -> String {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}

struct AboutSettings: View {
    @Environment(Updater.self) private var updater
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.checkUpdates) private var checkUpdates = true

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sleeve").font(.app(.title2).bold())
                    Text("Version \(Updater.current) (\(Updater.build))").foregroundStyle(.secondary).textSelection(.enabled)
                    if let installing = updater.installing {
                        Text(installing).font(.app(.callout)).foregroundStyle(.secondary)
                    } else if updater.update != nil && engine.busy {
                        Text(engine.running ? "Stop the current run to update." : "Wait for the write to Music to finish to update.")
                            .font(.app(.callout)).foregroundStyle(.secondary)
                    } else if let status = updater.status {
                        Text(status).font(.app(.callout)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                if let update = updater.update {
                    Button { Task { await updater.install(update) } } label: {
                        Text("Install Update").opacity(updater.installing != nil ? 0 : 1)
                            .overlay { if updater.installing != nil { ProgressView().controlSize(.small) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.busy || updater.installing != nil)
                } else {
                    Button { Task { await updater.check(userInitiated: true) } } label: {
                        Text("Check for Updates").opacity(updater.checking ? 0 : 1)
                            .overlay { if updater.checking { ProgressView().controlSize(.small) } }  // keeps the button's width
                    }
                    .disabled(updater.checking)
                }
            }
            Toggle("Check for updates when Sleeve opens", isOn: $checkUpdates)
                .toggleStyle(.checkbox)
                .padding(.leading, 64 + 14)  // under the name, not the icon
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Text("What's new").font(.app(.headline))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if updater.releases.isEmpty {
                            if let error = updater.historyError {
                                Text("Couldn't load the release history: \(error)").foregroundStyle(.secondary)
                            } else {
                                ProgressView().frame(maxWidth: .infinity)
                            }
                        }
                        ForEach(updater.releases) { ReleaseNotes(release: $0) }
                    }
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(20)
        .task { await updater.loadReleases() }  // fresh each time: notes can change after a release
    }
}

struct AdvancedSettings: View {
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.onboarded) private var onboarded = true
    @AppStorage(Pref.onboardingStep) private var onboardingStep = 0
    @Environment(\.openWindow) private var openWindow
    @State private var done: String?
    @State private var forgetting = false

    /// Asks where to save the debug report, then writes it there.
    func exportReport() async {
        let text = await engine.debugReport()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Sleeve debug report \(Date().formatted(.iso8601.year().month().day())).txt"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8); NSWorkspace.shared.activateFileViewerSelecting([url]) }
        catch { engine.error = error.localizedDescription }
    }

    var body: some View {
        Form {
            Section("Troubleshooting") {
                ActionRow(title: "Debug report", detail: "A text file with Sleeve's version, settings, split albums and recent activity, to send to whoever is helping you. It includes album and song names.") {
                    Button("Export…") { Task { await exportReport() } }
                }
            }
            Section {
                ActionRow(title: "Checked songs", detail: "The next run looks at every song again, not only new ones, and lists albums you removed from Not found again.") {
                    Button("Forget…") { forgetting = true }.disabled(engine.busy)
                        .confirmationDialog("Forget which songs Sleeve has checked?", isPresented: $forgetting) {
                            Button("Forget", role: .destructive) { engine.forgetSeen(); done = String(localized: "The next run will look at every song again.") }
                        } message: {
                            Text("Checking a big library again can take hours. Albums you removed from Not found are listed again, on your other Macs too.")
                        }
                }
                ActionRow(title: "Catalog cache", detail: "Album lookups saved on this Mac. The next run asks Apple's store again, so it's slower.") {
                    Button("Clear Cache") { Task { await engine.clearCache(); done = String(localized: "Cache cleared.") } }
                }
                ActionRow(title: "Setup", detail: "Walks through access to Music, sources, store and automation again. Your albums and history are kept.") {
                    Button("Set Up Again…") {
                        onboardingStep = 0
                        onboarded = false
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .disabled(engine.busy)
                }
            } header: {
                Text("Start over")
            } footer: {
                if let done { Text(done).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}
