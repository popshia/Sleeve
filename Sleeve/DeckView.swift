import SleeveCore
import SwiftUI

struct OverviewView: View {
    @Environment(Engine.self) private var engine
    @Binding var pane: Pane?
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @AppStorage(Pref.ignoreCache) private var ignoreCache = false
    @AppStorage(Pref.watchLibrary) private var watchLibrary = false
    @AppStorage(Pref.scheduleOn) private var scheduleOn = false
    @AppStorage(Pref.wholeLibrary) private var wholeLibrary = false
    @AppStorage(Pref.sources) private var sourcesJSON = "[]"  // redraws when the sources change
    @AppStorage(SettingsView.tabKey) private var settingsTab = "automation"
    @Environment(\.openSettings) private var openSettings
    @State private var showSources = false
    @AppStorage(albumsLanguageKey) private var albumsLanguage = ""
    @AppStorage(Pref.jp) private var jp = true
    @AppStorage(Pref.tw) private var tw = true
    @AppStorage(Pref.en) private var en = true

    var shown: AlbumRecord? { engine.current ?? engine.results.last(where: { $0.artwork != nil }) }

    var body: some View {
        GeometryReader { geo in
            // record and sleeve fill the left and grow with the window; controls sit in a column on the right.
            // Narrow windows stack the two and scroll.
            let wide = geo.size.width >= 760
            let pad: CGFloat = wide ? 48 : 24
            let column = min(max(geo.size.width * 0.3, 320), 400)
            // capped so the record stays a comfortable size in a full-screen window
            let disc = wide ? min(max((geo.size.width - column - pad * 3.5) / DeckRecord.widthRatio, 130),
                                  (geo.size.height - pad * 2) / DeckRecord.heightRatio, 480)
                            : min(max((geo.size.width - pad * 2) / DeckRecord.widthRatio, 120), geo.size.height * 0.45 / DeckRecord.heightRatio, 260)
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing: pad * 1.5) {  // kept together in the middle, not pushed to the edges
                            hero(disc)
                            panel.frame(width: column)
                        }
                    } else {
                        VStack(spacing: 28) {
                            hero(disc)
                            panel.frame(maxWidth: 440)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(pad)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)  // only scrolls when the window is too short
        }
        .navigationTitle("Deck")
        .toolbar {
            // an icon-only toolbar item, which macOS 26 draws as a round glass button
            ToolbarItem(placement: .primaryAction) {
                Button { openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    .labelStyle(.iconOnly)
                    .help("Settings (⌘,)")
            }
        }
    }

    func hero(_ disc: CGFloat) -> some View {
        let next = OnDeck(artwork: shown?.artworkURL(size: 800), label: label)
        return DeckRecord(artwork: (onDeck ?? next).artwork, label: (onDeck ?? next).label, playing: engine.busy, size: disc)
            // the label changes with the cover: only once the new cover has loaded
            .task(id: next) {
                if let url = next.artwork { _ = await ImageCache.load(url) }
                guard !Task.isCancelled else { return }
                onDeck = next
            }
    }

    /// What the record shows: a cover and the label that goes with it.
    struct OnDeck: Equatable { var artwork: URL?; var label: PaperLabel.Lines }
    @State private var onDeck: OnDeck?

    var label: PaperLabel.Lines {
        guard let r = shown else { return .init(title: "Sleeve", subtitle: String(localized: "Every song, in its own words"), top: "SLEEVE RECORDS", bottom: "33⅓ RPM") }
        return .init(title: r.key.album, subtitle: r.displayArtist,
                     top: engine.running ? String(localized: "NOW CHECKING") : engine.progress != nil ? String(localized: "NOW WRITING") : String(localized: "LAST CHECKED"),
                     bottom: [r.region?.rawValue.uppercased(), "33⅓"].compactMap { $0 }.joined(separator: " · "))
    }

    var panel: some View {
        VStack(alignment: .leading, spacing: 24) {
            status
            controls
            options
            stats
        }
    }

    var status: some View {
        let (done, total) = engine.progress.map { ($0.done, $0.total) } ?? (engine.done, engine.total)
        return VStack(alignment: .leading, spacing: 8) {
            Text(engine.running ? (engine.stopping ? "STOPPING" : "CHECKING") : engine.writing ? "WRITING" : engine.lastStopped ? "STOPPED" : "READY")
                .font(.app(.caption).weight(.bold)).tracking(1.5).foregroundStyle(engine.busy ? Theme.accentText : .secondary)
            if working {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(done)").font(.app(size: 40, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("/ \(total)").font(.app(.title3).weight(.semibold)).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(Theme.accent)
                            .frame(width: geo.size.width * CGFloat(done) / CGFloat(max(total, 1)))
                            .animation(.easeOut, value: done)
                    }
                }
                .frame(height: 5)
            } else if let headline {
                Text(headline).font(.app(size: 26, weight: .bold, design: .rounded)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            TimelineView(.periodic(from: .now, by: 30)) { _ in  // keeps "Last run 5 minutes ago" current
                Text(subtitle).font(.app(.callout)).foregroundStyle(.secondary).lineLimit(2)
            }
            if !working {
                if engine.unanswered > 0 {
                    warning(plain(AttributedString(localized: "Apple's store didn't answer for ^[\(engine.unanswered) album](inflect: true). The next run tries again.")))
                }
                if let issue = engine.backgroundIssue { warning(String(localized: "The last background check failed: \(issue)")) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(engine.running ? "Checking" : engine.writing ? "Writing" : engine.lastStopped ? "Stopped" : "Ready")
        .accessibilityValue(!working ? [headline, subtitle, engine.backgroundIssue].compactMap { $0 }.joined(separator: ". ")
                            : engine.progress != nil ? String(localized: "\(done) of \(total) songs. \(subtitle)") : String(localized: "\(done) of \(total) albums. \(subtitle)"))
    }

    /// Something counts up on the Deck. Otherwise it says what the last run left to do.
    var working: Bool { engine.running || engine.progress != nil }
    var headline: String? {
        if !engine.review.isEmpty { return plain(AttributedString(localized: "^[\(engine.review.count) album](inflect: true) to review")) }
        return engine.lastRun == nil ? nil : String(localized: "Nothing to review")
    }

    func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.app(.caption)).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    var subtitle: String {
        if let p = engine.progress, !engine.running { return p.title + "\n" + WriteBar.detail(p) }
        if engine.running {
            let now = engine.current.map { "\($0.key.album) · \($0.displayArtist)\n" } ?? ""  // the label spins, so say it here too
            guard let started = engine.startedAt, engine.done > 0 else { return now + engine.phase }
            let left = Date().timeIntervalSince(started) / Double(engine.done) * Double(engine.total - engine.done)
            let f = DateComponentsFormatter(); f.unitsStyle = .abbreviated; f.allowedUnits = [.hour, .minute]
            return now + String(localized: "About \(f.string(from: max(left, 60)) ?? "") left")
        }
        if let checked = engine.upToDate {
            let when = checked.formatted(.relative(presentation: .named))
            return wholeLibrary ? String(localized: "No new songs in your library · checked \(when)")
                                : String(localized: "No new songs in your sources · checked \(when)")
        }
        if let last = engine.lastRun {
            let when = last.formatted(.relative(presentation: .named))
            return engine.lastStopped ? String(localized: "Stopped \(when) · \(engine.lastSummary)")
                                      : String(localized: "Last run \(when) · \(engine.lastSummary)")
        }
        return String(localized: "Songs from any region get their titles, artists and albums back in their own language.")
    }

    @ViewBuilder var controls: some View {
        VStack(spacing: 10) {
            if engine.running {
                Button { engine.stop() } label: {
                    Label(engine.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill").font(.app(.headline)).frame(maxWidth: .infinity)
                }
                .glassButton().controlSize(.extraLarge).disabled(engine.stopping)
            } else if engine.progress != nil {
                Button { engine.stopWriting() } label: {
                    Label(engine.writeStopping ? "Stopping…" : "Stop", systemImage: "stop.fill").font(.app(.headline)).frame(maxWidth: .infinity)
                }
                .glassButton().controlSize(.extraLarge).disabled(engine.writeStopping)
                .help("Stop after the album that's being written (⌘.). What's written stays and is in History.")
            } else {
                if !engine.review.isEmpty {  // what's waiting for you comes before finding more
                    Button { albumsLanguage = ""; pane = .albums } label: {
                        Label("Review", systemImage: "square.stack").font(.app(.headline)).frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true).controlSize(.extraLarge)
                }
                Button { engine.runNow() } label: {
                    Label("Run", systemImage: "play.fill").font(.app(.headline)).frame(maxWidth: .infinity)
                }
                .glassButton(prominent: engine.review.isEmpty).controlSize(.extraLarge).disabled(engine.busy)
                .help(ignoreCache || engine.recheck ? "Check every song in your sources again (⌘R)" : "Check songs in your sources that Sleeve hasn't seen yet (⌘R)")
                if engine.recheck && !ignoreCache {
                    Label("Settings or Sleeve changed: the next run checks every song again", systemImage: "arrow.triangle.2.circlepath")
                        .font(.app(.caption)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                Text("Or drag songs or albums from Music onto this window")
                    .font(.app(.caption)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
    }

    var options: some View {
        VStack(spacing: 0) {
            OptionRow(icon: "square.and.pencil", title: "Mode") {
                Picker("Mode", selection: $autoWrite) {
                    Text("Review first").tag(false)
                    Text("Auto write").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .help("Auto write writes complete albums with clear evidence; everything else waits in Review")
            Divider().padding(.leading, 44)
            Button { showSources.toggle() } label: {
                OptionRow(icon: "music.note.list", title: "Sources") {
                    HStack(spacing: 6) {
                        if !wholeLibrary && !engine.missingSources.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        disclosure(sourcesText)
                    }
                }
            }
                .buttonStyle(.plain)
                .help(!wholeLibrary && !engine.missingSources.isEmpty
                      ? String(localized: "Music has no playlist named \(engine.missingSources.formatted(.list(type: .and))). Choose your sources again.")
                      : String(localized: "Choose languages, playlists and folders"))
                .popover(isPresented: $showSources, arrowEdge: .leading) {
                    // as tall as its rows, so it grows and shrinks with them
                    SourcesPanel().environment(engine).frame(width: 420).fixedSize(horizontal: false, vertical: true)
                }
            Divider().padding(.leading, 44)
            OptionRow(icon: "clock", title: "Auto run") {
                HStack(spacing: 10) {
                    if autoRun.wrappedValue {
                        Button { settingsTab = "automation"; openSettings() } label: { Image(systemName: "gearshape") }
                            .buttonStyle(.borderless).help("Auto run settings")
                    }
                    Toggle("Auto run", isOn: autoRun).toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            .help("Check new songs in the background when the library changes or on a schedule")
            Divider().padding(.leading, 44)
            OptionRow(icon: "arrow.clockwise", title: "Check every song again") {
                Toggle("Check every song again", isOn: $ignoreCache).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            .help("Run checks every song in your sources again, not only songs Sleeve hasn't seen")
        }
        .glassPanel(cornerRadius: 14)
    }

    /// On when either background trigger is on; turning it on with neither set starts watching the library.
    var autoRun: Binding<Bool> {
        Binding(get: { watchLibrary || scheduleOn }, set: { on in
            if on { if !watchLibrary && !scheduleOn { watchLibrary = true } } else { watchLibrary = false; scheduleOn = false }
            engine.applySettings()
        })
    }

    var sourcesText: String {
        if wholeLibrary { return String(localized: "Whole library") }
        let names = engine.sources.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = names.first else { return String(localized: "None") }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
    }

    func disclosure(_ value: String) -> some View {
        HStack(spacing: 6) {
            Text(value).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName: "chevron.right").font(.app(.caption).weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// A chip with a count of albums: To review opens Review, Written opens History.
    func chip(_ filter: AlbumFilter, _ label: LocalizedStringKey, tint: Color = .primary) -> some View {
        let inReview = Set(engine.review.map(\.key))
        return StatChip(value: engine.albums.filter { filter.matches($0, inReview: inReview) }.count, label: label, tint: tint) {
            if filter == .review { albumsLanguage = "" }  // so the list shows what the chip counted
            pane = filter == .review ? .albums : .history
        }
        .help(filter == .review ? "\(filter.detail). Click to see them in Review." : "\(filter.detail). Click to see them in History.")
    }

    var stats: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                chip(.review, "To review", tint: .orange)
                chip(.written, "Written", tint: .green)
            }
            LanguageBar(albums: engine.review,
                        languages: [jp ? .jp : nil, tw ? .tw : nil, en ? .en : nil].compactMap { $0 }) { origin in
                albumsLanguage = origin.rawValue
                pane = .albums
            }
            .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 2)
        }
        .padding(4)
        .glassPanel(cornerRadius: 14)
    }
}

/// A row of the deck's options card: icon, title, and a control or value on the right.
struct OptionRow<Trailing: View>: View {
    var icon: String
    var title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
            Text(title)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

/// The albums waiting in Review, in the languages turned on under Songs to fix, as one bar split into parts with a
/// legend below it. Clicking a language opens Review on it.
struct LanguageBar: View {
    var albums: [AlbumRecord]
    var languages: [AlbumOrigin]
    var open: (AlbumOrigin) -> Void

    static func color(_ o: AlbumOrigin) -> Color {
        switch o {
        case .jp: Theme.jp
        case .tw: Theme.tw
        case .en: Theme.en
        case .other: .white.opacity(0.28)
        case .notFound: .white.opacity(0.12)
        }
    }

    var body: some View {
        let counts = Dictionary(grouping: albums, by: \.origin).mapValues(\.count)
        let parts = languages.compactMap { o in counts[o].map { (o, $0) } }
        let total = parts.reduce(0) { $0 + $1.1 }
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(parts, id: \.0) { o, n in
                            Self.color(o).frame(width: max(3, (geo.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(n) / CGFloat(total)))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                FlowLegend(parts: parts, open: open)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Albums to review by language")
        }
    }
}

/// The bar's legend: one clickable entry per language, wrapping onto more lines when needed.
struct FlowLegend: View {
    var parts: [(AlbumOrigin, Int)]
    var open: (AlbumOrigin) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(parts, id: \.0) { o, n in
                Button { open(o) } label: {
                    HStack(spacing: 5) {
                        Circle().fill(LanguageBar.color(o)).frame(width: 7, height: 7)
                        Text(o.label).lineLimit(1)
                        Text("\(n)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.app(.caption))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show these albums in Review")
            }
        }
    }
}

/// A count in the deck's stats strip; clicking it opens the pane with the details.
struct StatChip: View {
    var value: Int
    var label: LocalizedStringKey
    var tint: Color = .primary
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(value)").font(.app(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint).contentTransition(.numericText())
                Text(label).font(.app(.caption2)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(.white.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(Text(label))
        .accessibilityValue("\(value)")
    }
}
