import AppKit
import CoreServices
import SleeveCore
import SwiftUI
@preconcurrency import UserNotifications

// MARK: - Music access

/// Whether macOS lets Sleeve send Apple events to Music (Privacy & Security → Automation).
/// The osascript processes Sleeve starts count as Sleeve, so this is the same permission runs need.
enum MusicAccess {
    enum State { case granted, denied, notAsked, closed }  // closed: Music isn't open, so macOS can't say
    static let bundleID = "com.apple.Music"

    /// With `ask`, macOS shows its prompt if it hasn't been answered yet. Music must be running for an answer.
    static func check(ask: Bool) async -> State {
        if ask { await launchMusic() }
        return await Task.detached {
            for _ in 0..<20 {  // Music takes a moment to answer after launching
                let status = permission(ask: ask)
                switch status {
                case noErr: return .granted
                case OSStatus(errAEEventNotPermitted): return .denied
                case OSStatus(procNotFound) where ask: try? await Task.sleep(for: .milliseconds(500))
                case OSStatus(procNotFound): return .closed
                default: return .notAsked
                }
            }
            return .closed
        }.value
    }

    /// Blocks while the prompt is up, so it runs off the main thread.
    private static func permission(ask: Bool) -> OSStatus {
        var target = AEAddressDesc()
        let id = Array(bundleID.utf8)
        AECreateDesc(typeApplicationBundleID, id, id.count, &target)
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask)
    }

    /// Opens Music hidden, if it isn't running.
    static func launchMusic() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }
}

// MARK: - Interface language

/// The app's own language, set in its AppleLanguages default. It takes effect after a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, zhHant = "zh-Hant"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: String(localized: "Same as macOS")
        case .en: "English"
        case .zhHant: "繁體中文"
        }
    }

    static var chosen: AppLanguage {
        get {
            let set = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
            return set?.first.flatMap(AppLanguage.init(rawValue:)) ?? .system
        }
        set {
            if newValue == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
            else { UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages") }
        }
    }

    /// The localization this choice shows after a relaunch.
    var resolved: String {
        let prefs = self == .system
            ? CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
            : [rawValue]
        return Bundle.preferredLocalizations(from: Bundle.main.localizations.filter { $0 != "Base" }, forPreferences: prefs).first ?? "en"
    }

    /// The localization the app is showing now.
    static var showing: String { Bundle.main.preferredLocalizations.first ?? "en" }
    var needsRelaunch: Bool { resolved != Self.showing }

    /// Quits and opens the app again once this process has gone.
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; open "$1""#,
                       "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundleURL.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Store

enum Store {
    /// The Apple Music account's country, from Music's own preferences.
    static var account: String? {
        let ids = ["143441": "us", "143444": "gb", "143455": "ca", "143460": "au", "143461": "nz", "143449": "ie",
                   "143462": "jp", "143470": "tw", "143463": "hk", "143464": "sg", "143466": "kr", "143465": "cn",
                   "143473": "my", "143475": "th", "143474": "ph", "143443": "de", "143442": "fr"]
        let raw = CFPreferencesCopyAppValue("ICDefaultsKeyLastKnownSubscriptionStatusBaseCacheKey" as CFString, "com.apple.itunescloud" as CFString)
        let id = (raw as? [String: Any])?["storefrontID"].map { "\($0)" }
        return id.flatMap { ids[$0] }
    }

    /// Stores to find songs in by the names Music shows. Music shows the account's store in Music's language,
    /// which for an English Music is often the US store's names: the store that worked last time goes first.
    /// The UK store comes last: it has English names for songs the US store doesn't sell.
    static var lookupCandidates: [String] {
        var out: [String] = []
        for c in [UserDefaults.standard.string(forKey: Pref.sourceStore), account, "us", "gb"] {
            if let c, !c.isEmpty, !out.contains(c) { out.append(c) }
        }
        return out
    }
}

extension NameSource {
    var label: String {
        switch self {
        case .taiwan: String(localized: "Taiwan store, for every song")
        case .own: String(localized: "Each song's own store")
        }
    }
    var detail: String {
        switch self {
        case .taiwan: String(localized: "Japanese songs get the Taiwan store's names too. Albums the Taiwan store doesn't sell get the Japan store's names. English songs get the US store's names.")
        case .own: String(localized: "Japanese songs get the Japan store's names, Chinese songs the Taiwan store's, English songs the US store's.")
        }
    }
}

/// Where new names come from, for setup and Settings.
struct NamesPicker: View {
    @AppStorage(Pref.names) private var names = NameSource.taiwan
    var radio = false

    var body: some View {
        let picker = Picker("Names come from", selection: $names) {
            ForEach([NameSource.taiwan, .own], id: \.self) { Text($0.label).tag($0) }
        }
        if radio { picker.pickerStyle(.radioGroup) } else { picker }
    }
}

// MARK: - Setup

enum SetupStep: Int, CaseIterable {
    case welcome, access, sources, names, automation, done

    var title: LocalizedStringKey {
        switch self {
        case .welcome: "Welcome to Sleeve"
        case .access: "Allow Sleeve to use Music"
        case .sources: "Choose what to check"
        case .names: "Song names"
        case .automation: "Writing and automation"
        case .done: "You're all set"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .welcome: "Sleeve gives songs from any region in Apple Music their titles, artists and albums back in their own language. A few choices first."
        case .access: "Sleeve reads your playlists and writes names through the Music app. macOS asks you once."
        case .sources: "Pick the playlists and folders with the songs to fix, or check the whole library."
        case .names: "Choose which songs to fix and which Apple Music store their original names come from."
        case .automation: "Choose how changes are written and whether Sleeve checks new songs by itself."
        case .done: "You can change any of this later on the Deck and in Settings."
        }
    }
}

/// First-launch setup, shown in the main window until it's finished. Settings → Advanced can start it again.
struct OnboardingView: View {
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.onboardingStep) private var stepRaw = 0
    @AppStorage(Pref.onboarded) private var onboarded = false
    @AppStorage("lastPane") private var lastPane = Pane.overview
    @State private var language = AppLanguage.chosen
    @State private var access: MusicAccess.State?
    @State private var formHeights: [SetupStep: CGFloat] = [:]  // each step's form at its full height
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    var step: SetupStep { SetupStep(rawValue: stepRaw) ?? .welcome }
    var chromeHeight: CGFloat { headerHeight + footerHeight }

    var body: some View {
        // header, form and buttons sit together in the middle of the window; a form taller than the
        // room left scrolls inside it
        GeometryReader { geo in
            let room = max(geo.size.height - chromeHeight, 140)
            let natural = formHeights[step] ?? 0
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    header.padding(.horizontal, 32).padding(.top, 12).padding(.bottom, 4)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                content
                    .scrollContentBackground(.hidden)
                    .naturalHeight { formHeights[step] = $0 }
                    .frame(maxWidth: TextSize.of(620))
                    .frame(height: natural > 0 ? min(natural, room) : room)
                    .id(step)  // each step starts scrolled to the top
                footer.padding(.horizontal, 32).padding(.vertical, 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(AmbientBackground(artwork: nil))
        .transparentToolbar()
        .navigationTitle("")
        .task { access = await MusicAccess.check(ask: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { access = await MusicAccess.check(ask: false) }  // back from System Settings
        }
    }

    var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(SetupStep.allCases, id: \.self) { s in
                    Capsule().fill(s.rawValue <= step.rawValue ? Theme.accent : .white.opacity(0.18))
                        .frame(width: s == step ? 22 : 8, height: 8)
                }
            }
            .animation(.snappy, value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(SetupStep.allCases.count)")
            Text(step.title).font(.app(.title).bold()).multilineTextAlignment(.center)
            Text(step.subtitle).font(.app(.callout)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: TextSize.of(520)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder var content: some View {
        switch step {
        case .welcome: WelcomeStep(language: $language)
        case .access: AccessStep(access: $access)
        case .sources:
            // listing playlists before access is settled would set off macOS's prompt mid-step
            if access == .granted { SourcesPanel(languages: false, pruneMissing: true) } else { NeedsAccess() }
        case .names: NamesStep()
        case .automation: AutomationStep()
        case .done: SummaryStep(access: access)
        }
    }

    var footer: some View {
        HStack(spacing: 10) {
            if step != .welcome {
                Button("Back") { go(-1) }.glassButton().controlSize(.large)
            }
            Spacer()
            switch step {
            case .welcome:
                // names the language it switches to, also when that is "Same as macOS"
                Button(language.needsRelaunch ? "Relaunch in \(AppLanguage(rawValue: language.resolved)?.label ?? language.label)" : "Continue") {
                    AppLanguage.chosen = language
                    if language.needsRelaunch { stepRaw = SetupStep.access.rawValue; AppLanguage.relaunch() } else { go(1) }
                }
                .glassButton(prominent: true).controlSize(.large).keyboardShortcut(.defaultAction)
            case .access:
                Button(access == .granted ? "Continue" : "Skip for Now") { go(1) }
                    .glassButton(prominent: access == .granted).controlSize(.large).keyboardShortcut(.defaultAction)
            case .done:
                Button("Not Now") { finish(run: false) }.glassButton().controlSize(.large)
                Button { finish(run: true) } label: { Label("Run Now", systemImage: "play.fill") }
                    .glassButton(prominent: true).controlSize(.large).keyboardShortcut(.defaultAction)
                    .disabled(access != .granted && access != .closed)
            default:
                Button("Continue") { go(1) }.glassButton(prominent: true).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: TextSize.of(620))
    }

    func go(_ delta: Int) {
        withAnimation(.snappy) { stepRaw = min(max(stepRaw + delta, 0), SetupStep.done.rawValue) }
    }

    func finish(run: Bool) {
        engine.applySettings()
        stepRaw = 0
        lastPane = .overview
        withAnimation { onboarded = true }
        if run { engine.runNow() }
    }
}

private struct WelcomeStep: View {
    @Binding var language: AppLanguage

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Setup takes about a minute.").font(.app(.headline))
                        Text("Sleeve asks for access to Music, the songs to check, and how to write changes. Nothing is written until you say so.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Picker("Interface language", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text(language.needsRelaunch ? "Sleeve reopens in the new language and continues setup." : "The language of Sleeve's own windows and menus. Song names are covered next.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccessStep: View {
    @Binding var access: MusicAccess.State?
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    statusIcon.font(.app(.title2)).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle).font(.app(.headline))
                        Text(statusDetail).font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    action
                }
                .padding(.vertical, 4)
            } footer: {
                Text("Music opens in the background if it isn't running. Sleeve only changes song, artist and album names, and saves a backup before every write.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder var statusIcon: some View {
        switch access {
        case .granted: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .denied: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .notAsked, .closed: Image(systemName: "music.note").foregroundStyle(Theme.accent)
        case nil: ProgressView().controlSize(.small)
        }
    }

    var statusTitle: LocalizedStringKey {
        switch access {
        case .granted: "Sleeve can use Music"
        case .denied: "Access to Music is turned off"
        case .closed: "Music isn't open"
        default: "Not allowed yet"
        }
    }

    var statusDetail: LocalizedStringKey {
        switch access {
        case .granted: "You're ready to choose what to check."
        case .denied: "Turn on Music under Sleeve in System Settings → Privacy & Security → Automation, then come back."
        case .closed: "Click Open Music so Sleeve can see whether it's allowed. If macOS asks, click OK."
        default: "Click Allow, then OK when macOS asks whether Sleeve may control Music."
        }
    }

    @ViewBuilder var action: some View {
        switch access {
        case .denied:
            Button("Open System Settings") { MusicAccess.openSettings() }.glassButton()
        case .notAsked, .closed:
            Button {
                asking = true
                Task { access = await MusicAccess.check(ask: true); asking = false }
            } label: {
                if asking { ProgressView().controlSize(.small) } else { Text(access == .closed ? "Open Music" : "Allow…") }
            }
            .glassButton(prominent: true).disabled(asking)
        default: EmptyView()
        }
    }
}

private struct NamesStep: View {
    @AppStorage(Pref.jp) private var jp = true
    @AppStorage(Pref.tw) private var tw = true
    @AppStorage(Pref.en) private var en = true
    @AppStorage(Pref.fixOwn) private var fixOwn = false
    @AppStorage(Pref.names) private var names = NameSource.taiwan

    var body: some View {
        Form {
            Section {
                Toggle("Japanese songs", isOn: $jp)
                Toggle("Chinese songs", isOn: $tw)
                Toggle("English songs", isOn: $en)
                Toggle("My own upload songs", isOn: $fixOwn)
                    .help("Uploaded, matched and imported files. Off checks only Apple Music and iTunes Store songs. Needs iCloud Music Library (Sync Library) to tell them apart. Songs you drag onto Sleeve are checked anyway.")
            } header: {
                Text("Songs to fix")
            } footer: {
                if !jp && !tw && !en { Text("Turn on at least one, or Sleeve has nothing to do.").foregroundStyle(.orange) }
            }
            Section {
                NamesPicker(radio: true)
            } footer: {
                Text(names.detail).foregroundStyle(.secondary)
            }
            Section {
                Text("For example, the artist Kenshi Yonezu & Masaki Suda becomes 米津玄師 & 菅田將暉 with the Taiwan store, and 米津玄師 & 菅田 将暉 with the Japan store.")
                    .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

private struct NeedsAccess: View {
    var body: some View {
        Form {
            Section {
                Label("Go back a step and open Music or allow access to it to see your playlists.", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AutomationStep: View {
    @Environment(Engine.self) private var engine
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @AppStorage(Pref.watchLibrary) private var watchLibrary = false
    @AppStorage(Pref.scheduleOn) private var scheduleOn = false
    @AppStorage(Pref.scheduleHours) private var scheduleHours = 6.0
    @AppStorage(Pref.backgroundAutoWrite) private var backgroundAutoWrite: Bool?  // nil: as chosen under Writing
    @AppStorage(Pref.notify) private var notify = true
    @AppStorage(Pref.hideDock) private var hideDock = false
    @AppStorage(Pref.keepAwake) private var keepAwake = true
    @AppStorage(Pref.checkUpdates) private var checkUpdates = true

    var body: some View {
        Form {
            Section {
                Picker("When you run Sleeve", selection: $autoWrite) {
                    Text("Show changes for review first").tag(false)
                    Text("Write confident changes automatically").tag(true)
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("Writing")
            } footer: {
                Text("Confident means a complete album with clear evidence. Everything else waits in Review, and every write is backed up in History.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Check when the Music library changes", isOn: $watchLibrary)
                Toggle("Check on a schedule", isOn: $scheduleOn)
                if scheduleOn {
                    Stepper("Every \(scheduleHours.formatted()) hours", value: $scheduleHours, in: 1...48, step: 1)
                }
                Toggle("Write confident changes in background checks", isOn: Binding(get: { backgroundAutoWrite ?? autoWrite }, set: { backgroundAutoWrite = $0 }))
                    .disabled(!watchLibrary && !scheduleOn)
                Toggle("Notify me when a background check finds changes", isOn: $notify)
                    .disabled(!watchLibrary && !scheduleOn)
            } header: {
                Text("Auto run")
            } footer: {
                Text("Background checks only look at songs Sleeve hasn't seen before.").foregroundStyle(.secondary)
            }
            Section("App") {
                Toggle("Start at login", isOn: Binding(get: { engine.startAtLogin }, set: { engine.startAtLogin = $0 }))
                Toggle("Hide Dock icon while no window is open", isOn: $hideDock)
                Toggle("Keep Mac awake while checking", isOn: $keepAwake)
                Toggle("Check for updates at launch", isOn: $checkUpdates)
            }
        }
        .formStyle(.grouped)
        .onChange(of: watchLibrary || scheduleOn) { requestNotifications() }
        .onChange(of: notify) { requestNotifications() }
    }

    /// Asks now, while setting up, rather than after the first background check.
    func requestNotifications() {
        guard notify && (watchLibrary || scheduleOn) else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
}

private struct SummaryStep: View {
    @Environment(Engine.self) private var engine
    var access: MusicAccess.State?
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @AppStorage(Pref.watchLibrary) private var watchLibrary = false
    @AppStorage(Pref.scheduleOn) private var scheduleOn = false
    @AppStorage(Pref.scheduleHours) private var scheduleHours = 6.0
    @AppStorage(Pref.wholeLibrary) private var wholeLibrary = false
    @AppStorage(Pref.jp) private var jp = true
    @AppStorage(Pref.tw) private var tw = true
    @AppStorage(Pref.en) private var en = true
    @AppStorage(Pref.names) private var names = NameSource.taiwan

    var body: some View {
        Form {
            Section {
                row("music.note", "Music access", access == .granted ? String(localized: "Allowed") : access == .closed ? String(localized: "Music isn't open") : String(localized: "Not allowed yet"),
                    warn: access != .granted)
                row("music.note.list", "Sources", sources, warn: !wholeLibrary && engine.sources.isEmpty)
                row("character.book.closed", "Songs to fix", languages, warn: !jp && !tw && !en)
                row("globe", "Names from", names.label)
                row("square.and.pencil", "Writing", autoWrite ? String(localized: "Auto write") : String(localized: "Review first"))
                row("clock", "Auto run", autoRun)
            } footer: {
                if access != .granted && access != .closed {
                    Text("Go back to allow access to Music before the first run.").foregroundStyle(.orange)
                } else {
                    Text(autoWrite ? "The first run checks every song in your sources and writes confident changes. The rest waits in Review."
                                   : "The first run checks every song in your sources. Nothing is written until you look at it in Review.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    func row(_ icon: String, _ title: LocalizedStringKey, _ value: String, warn: Bool = false) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(warn ? .orange : .secondary).lineLimit(1)
        } label: {
            Label(title, systemImage: icon)
        }
    }

    var sources: String {
        if wholeLibrary { return String(localized: "Whole library") }
        let names = engine.sources.map { $0.trimmingCharacters(in: .whitespaces) }
        return names.isEmpty ? String(localized: "None") : names.formatted(.list(type: .and))
    }

    var languages: String {
        let on = [jp ? String(localized: "Japanese") : nil, tw ? String(localized: "Chinese") : nil, en ? String(localized: "English") : nil].compactMap { $0 }
        return on.isEmpty ? String(localized: "None") : on.formatted(.list(type: .and))
    }

    var autoRun: String {
        switch (watchLibrary, scheduleOn) {
        case (false, false): String(localized: "Off")
        case (true, false): String(localized: "When the library changes")
        case (false, true): String(localized: "Every \(scheduleHours.formatted()) hours")
        case (true, true): String(localized: "When the library changes and every \(scheduleHours.formatted()) hours")
        }
    }
}

private extension View {
    /// Reports a scrolling form's full content height, so it can be sized to fit and centered.
    /// macOS 14 has no scroll geometry: the form then fills the space, as before.
    @ViewBuilder func naturalHeight(_ report: @escaping (CGFloat) -> Void) -> some View {
        if #available(macOS 15.0, *) {
            onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom } action: { _, h in report(h) }
        } else {
            self
        }
    }
}
