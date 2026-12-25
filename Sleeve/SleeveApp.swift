import SleeveCore
import SwiftUI

@main
struct SleeveApp: App {
    @State private var engine: Engine
    @State private var updater = Updater()
    @Environment(\.openWindow) private var openWindow

    init() {
        if Updater.renameLegacyBundle() { exit(0) }  // before Engine starts: the copy at Sleeve.app takes over
        _engine = State(initialValue: Engine())
    }

    var body: some Scene {
        Window("Sleeve", id: "main") {
            ContentView()
                .environment(engine)
                .environment(updater)
                .frame(minWidth: 720, minHeight: 500)
                .onAppear { engine.applySettings() }
        }
        .commands { SleeveCommands(engine: engine) }
        Settings {
            SettingsView().environment(engine).environment(updater)
        }
        MenuBarExtra {
            MenuContent().environment(engine)
        } label: {
            Image(systemName: engine.busy ? "music.note.list" : "music.note")
        }
    }
}

/// The menu bar's View and Library menus: every page and check, with their shortcuts.
struct SleeveCommands: Commands {
    var engine: Engine
    @AppStorage("lastPane") private var pane = Pane.overview
    @AppStorage(Pref.onboarded) private var onboarded = false
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            page("Deck", .overview, "1")
            page("Review", .albums, "2")
            page("Duplicate artists", .artists, "3")
            page("Split albums", .splits, "4")
            page("History", .history, "5")
            Divider()
        }
        CommandMenu("Library") {
            Button("Run") { engine.runNow() }.keyboardShortcut("r").disabled(engine.busy || !onboarded)
            Button("Stop") { engine.stop() }.keyboardShortcut(".")
                .disabled(!(engine.running && !engine.stopping || engine.progress != nil && !engine.writeStopping))
            Divider()
            Button("Check for Duplicate Artists") { show(.artists); Task { await engine.findArtists() } }.disabled(engine.busy || !onboarded)
            Button("Check for Split Albums") { show(.splits); Task { await engine.findSplits() } }.disabled(engine.busy || !onboarded)
        }
    }

    func page(_ title: LocalizedStringKey, _ to: Pane, _ key: KeyEquivalent) -> some View {
        Button(title) { show(to) }.keyboardShortcut(key).disabled(!onboarded)
    }

    func show(_ to: Pane) {
        pane = to
        openWindow(id: "main")
    }
}

struct MenuContent: View {
    @Environment(Engine.self) private var engine
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let p = engine.progress, !engine.running {
            Text("\(p.title) (\(p.done)/\(p.total))")
        } else if engine.running {
            Text("\(engine.phase) (\(engine.done)/\(engine.total))")
        } else if engine.lastSummaryLines.isEmpty {
            Text("Ready")
        } else {
            ForEach(Array(engine.lastSummaryLines.enumerated()), id: \.offset) { Text($0.element) }  // one count a line keeps the menu narrow
        }
        if case let n = engine.review.count, n > 0 { Text(plain(AttributedString(localized: "^[\(n) album](inflect: true) to review"))) }
        Divider()
        if engine.running || engine.progress != nil {
            Button("Stop") { engine.stop() }.disabled(engine.stopping || engine.writeStopping)
        } else {
            Button("Run") { engine.runNow() }.disabled(engine.busy)
        }
        Divider()
        Button("Open Sleeve") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)  // in front of other apps, also when Sleeve has no Dock icon
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Sleeve") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
