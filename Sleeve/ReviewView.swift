import SleeveCore
import SwiftUI

struct AlbumListView: View {
    @Environment(Engine.self) private var engine
    @State private var selection = Set<AlbumKey>()
    @State private var query = ""
    @State private var toWrite: [AlbumRecord]?  // asks before writing these
    @AppStorage(albumsLanguageKey) private var language = ""
    @State private var current: AlbumKey?  // the album shown on the right; the arrow keys move it
    @State private var anchor: AlbumKey?   // where a Shift-click range starts
    @State private var opened = false      // narrow windows show the list or the album, not both
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Only albums waiting in Review: written ones are in History.
    var records: [AlbumRecord] { engine.review }
    var inReview: Set<AlbumKey> { Set(engine.review.map(\.key)) }

    var shown: [AlbumRecord] {
        let origin = AlbumOrigin(rawValue: language)
        let byFilter = records.filter { origin == nil || $0.origin == origin }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return byFilter }
        return byFilter.filter { r in
            r.key.album.localizedCaseInsensitiveContains(q) || r.displayArtist.localizedCaseInsensitiveContains(q)
                || r.changes.contains { $0.after.values.contains { $0.localizedCaseInsensitiveContains(q) } }
        }
    }
    /// The list as it stands, worked out once per redraw: the header, the rows and the action bar all read it.
    struct Visible {
        var artists: [(name: String, records: [AlbumRecord])]
        var all: [AlbumRecord], selectable: [AlbumRecord], writable: [AlbumRecord]  // writable: only what's on screen
        var tracks: Int { writable.reduce(0) { $0 + $1.changes.count } }
        var allSelected: Bool { !selectable.isEmpty && selectable.count == writable.count }
    }

    /// Albums by artist, artists by name; the albums in the order of the list.
    func visible() -> Visible {
        let byArtist = Dictionary(grouping: shown, by: \.displayArtist)
        let artists = byArtist.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, byArtist[$0]!) }
        let all = artists.flatMap(\.1), selectable = all.filter { !$0.changes.isEmpty && !$0.written }
        return Visible(artists: artists, all: all, selectable: selectable, writable: selectable.filter { selection.contains($0.key) })
    }

    var body: some View {
        let v = visible()
        VStack(spacing: 0) {
            header(v)
            if !engine.missed.isEmpty && query.isEmpty {
                MissedBar().padding(.horizontal, 20).padding(.bottom, 8).frame(maxWidth: 1240)
            }
            if v.all.isEmpty {
                Group {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if !records.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing to review in this language", systemImage: "opticaldisc")
                    } description: {
                        Text("^[\(records.count) album](inflect: true) in other languages are waiting.")
                    } actions: {
                        Button("Show All Languages") { language = "" }.glassButton(prominent: true)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Nothing to review", systemImage: "opticaldisc")
                    } description: {
                        Text("Changes that need a look land here after a run.")
                    } actions: {
                        Button { engine.runNow() } label: { Label("Run", systemImage: "play.fill") }
                            .glassButton(prominent: true).disabled(engine.busy)
                    }
                }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)  // keeps the filter bar at the top
            } else {
                let shownNow = v.all.first { $0.key == current } ?? v.all[0]
                GeometryReader { geo in
                    let wide = geo.size.width >= 320 + TextSize.of(380)
                    HStack(alignment: .top, spacing: 16) {
                        if wide || !opened { list(v, shown: shownNow.key, wide: wide).frame(maxWidth: wide ? 320 : .infinity) }
                        if wide || opened {
                            VStack(alignment: .leading, spacing: 10) {
                                if !wide {
                                    Button { opened = false } label: { Label("All albums", systemImage: "chevron.left") }.glassButton()
                                        .keyboardShortcut(.cancelAction)
                                }
                                detail(shownNow, actions: v.writable.isEmpty && engine.progress == nil)
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20).padding(.top, 4)
                    .frame(maxWidth: 1240)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .navigationTitle("Review")
        .searchable(text: $query, placement: .toolbar, prompt: "Album, artist or new name")
        // the actions sit with the selection, at the bottom; the window's top only has the search field
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !v.writable.isEmpty && engine.progress == nil {
                actionBar(v).padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 4)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: v.writable.isEmpty)
        .confirmationDialog(plain(AttributedString(localized: "Write new names to ^[\((toWrite ?? []).reduce(0) { $0 + $1.changes.count }) track](inflect: true) in ^[\(toWrite?.count ?? 0) album](inflect: true)?")),
                            isPresented: Binding(get: { toWrite != nil }, set: { if !$0 { toWrite = nil } })) {
            Button("Write") {
                let w = toWrite ?? []
                selection.subtract(w.map(\.key)); toWrite = nil
                Task { await engine.write(w) }
            }
        } message: {
            Text("A backup is saved first. You can restore it from History.")
        }
        .onChange(of: query) { pruneSelection() }
        .onChange(of: language) { pruneSelection() }
    }

    /// The albums by artist on the left: a click shows one on the right, its box picks it for writing, and an
    /// artist's box picks all of the artist's albums.
    func list(_ v: Visible, shown: AlbumKey, wide: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
                    ForEach(v.artists, id: \.name) { artist, records in
                        let mine = records.filter { r in v.selectable.contains { $0.key == r.key } }
                        Section {
                            ForEach(records) { r in
                                ReviewListRow(record: r, failed: engine.failures[r.key] != nil, current: r.key == shown,
                                              selected: Binding(get: { selection.contains(r.key) },
                                                                set: { _ in pick(r, among: v.selectable) })) {
                                    listFocused = true; current = r.key; opened = true
                                }
                                .id(r.key)
                                .contextMenu {
                                    Button("Write…") { toWrite = [r] }.disabled(engine.busy)
                                    Button("Keep Current Names") { engine.dismissFromReview([r]); selection.remove(r.key) }
                                }
                            }
                        } header: {
                            HStack(spacing: 8) {
                                if !mine.isEmpty {
                                    let all = mine.allSatisfy { selection.contains($0.key) }, some = mine.contains { selection.contains($0.key) }
                                    Button {
                                        let keys = Set(mine.map(\.key))
                                        if keys.isSubset(of: selection) { selection.subtract(keys) } else { selection.formUnion(keys) }
                                    } label: {
                                        Image(systemName: all ? "checkmark.square.fill" : some ? "minus.square.fill" : "square")
                                            .foregroundStyle(some ? Theme.accent : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Select every album by \(artist)")
                                }
                                Text(artist.isEmpty ? String(localized: "Unknown artist") : artist)
                                    .font(.app(.caption).weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background.opacity(0.001))  // takes the clicks of the pinned header
                        }
                    }
                }
                .padding(6)
            }
            .glassPanel(cornerRadius: 14)
            // ↑ and ↓ move between albums, Space picks the shown one for writing
            .focusable()
            .focused($listFocused)
            .onKeyPress(.downArrow) { move(1, in: v, from: shown, proxy) }
            .onKeyPress(.upArrow) { move(-1, in: v, from: shown, proxy) }
            .onKeyPress(.return) {
                guard !wide else { return .ignored }
                current = shown; opened = true
                return .handled
            }
            .onKeyPress(.space) {
                guard let r = v.selectable.first(where: { $0.key == shown }) else { return .ignored }
                pick(r, among: v.selectable)
                return .handled
            }
        }
    }

    /// The shown album in full, with what to do with just this one.
    func detail(_ r: AlbumRecord, actions: Bool) -> some View {
        ScrollView {
            AlbumRow(record: r, failure: engine.failures[r.key], selected: Binding(
                get: { selection.contains(r.key) },
                set: { if $0 { selection.insert(r.key) } else { selection.remove(r.key) } }), showAll: true)
        }
        .scrollIndicators(.never)
        // stays in view however long the album is; albums picked in the list get the bar at the bottom of the page instead
        .safeAreaInset(edge: .bottom, spacing: 8) {
            if actions && !r.changes.isEmpty && !r.written {
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    Button { engine.dismissFromReview([r]); selection.remove(r.key) } label: {
                        Label("Keep current names", systemImage: "xmark.circle")
                    }
                    .glassButton().foregroundStyle(Theme.alert)
                    .help("Keep the current names for this album and take it out of Review")
                    Button { toWrite = [r] } label: {
                        Label("Write ^[\(r.changes.count) track](inflect: true)", systemImage: "square.and.pencil")
                    }
                    .glassButton().disabled(engine.busy)
                    .help("Write only this album to Music")
                }
                .labelStyle(.titleAndIcon)
                .padding(10)
                .glassPanel(cornerRadius: 14)
            }
        }
    }

    func move(_ step: Int, in v: Visible, from shown: AlbumKey, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let keys = v.all.map(\.key)
        guard let i = keys.firstIndex(of: shown) else { return .ignored }
        let next = keys[min(max(i + step, 0), keys.count - 1)]
        current = next
        withAnimation(.snappy) { proxy.scrollTo(next) }
        return .handled
    }

    /// The box picks or unpicks one album; with Shift, every album from the last one picked to this one.
    func pick(_ r: AlbumRecord, among selectable: [AlbumRecord]) {
        let keys = selectable.map(\.key)
        guard keys.contains(r.key) else { return }
        if NSEvent.modifierFlags.contains(.shift), let a = anchor, let from = keys.firstIndex(of: a), let to = keys.firstIndex(of: r.key) {
            selection.formUnion(keys[min(from, to)...max(from, to)])
        } else if selection.remove(r.key) == nil {
            selection.insert(r.key)
        }
        anchor = r.key
    }

    /// Only albums on screen stay selected, so Write never touches one you can't see.
    func pruneSelection() {
        let keys = Set(shown.map(\.key))
        selection = selection.filter(keys.contains)
    }

    /// Shown while albums are selected: what will be written, and the two things to do with it.
    func actionBar(_ v: Visible) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(v.writable.count) album](inflect: true) selected").font(.app(.callout).weight(.semibold))
                Text("^[\(v.tracks) track](inflect: true) will get new names").font(.app(.caption)).foregroundStyle(.secondary)
            }
            .monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            Button { engine.dismissFromReview(v.writable); selection = [] } label: {
                Label("Keep current names", systemImage: "xmark.circle")
            }
            .glassButton().foregroundStyle(Theme.alert)  // not a second filled button next to Write
            .disabled(!v.writable.contains { inReview.contains($0.key) })
            .help("Keep the current names for the selected albums and take them out of Review")
            Button { toWrite = v.writable } label: {
                Label("Write ^[\(v.tracks) track](inflect: true)", systemImage: "square.and.pencil")
            }
            .glassButton(prominent: true).disabled(engine.busy)
            .keyboardShortcut(.return, modifiers: .command)
            .help(engine.busy ? "Wait for the current run or write to finish" : "Write the selected albums to Music (⌘↩)")
        }
        .labelStyle(.titleAndIcon).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 960)
        .glassPanel(cornerRadius: 14)
        .frame(maxWidth: .infinity)
    }

    /// Language, counts and selection, above the list so they stay put while it scrolls.
    func header(_ v: Visible) -> some View {
        HStack(spacing: 12) {
            Picker("Language", selection: $language) {
                Text("All languages").tag("")
                Divider()
                ForEach([AlbumOrigin.jp, .tw, .en, .other], id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize().tint(.primary)
            .help("Show albums in one language only")
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {  // the count gives way first in narrow windows
                Text(selection.isEmpty ? "^[\(v.all.count) album](inflect: true)" : "\(v.writable.count) of \(v.all.count) selected")
                    .font(.app(.callout)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
            Button(v.allSelected ? "Select none" : "Select all") {
                selection = v.allSelected ? [] : Set(v.selectable.map(\.key))
            }
            .glassButton().disabled(v.selectable.isEmpty).fixedSize()
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
    }
}

/// Albums the catalog didn't find: why, when Sleeve looks again, and a button to look now.
struct MissedBar: View {
    @Environment(Engine.self) private var engine
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.app(.title3)).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plain(AttributedString(localized: "^[\(engine.missed.count) album](inflect: true) not found in Apple Music")))
                        .font(.app(.callout).weight(.semibold))
                    // no fixedSize here: it makes Review's minimum height the text's height at zero width, and the page spills off the window
                    Text("New releases can take a few days to reach Apple's search. Sleeve looks again every week.")
                        .font(.app(.caption)).foregroundStyle(.secondary).lineLimit(5)
                }
                Spacer(minLength: 8)
                Button(open ? "Hide" : "Show") { withAnimation(.snappy) { open.toggle() } }.glassButton()
                Button { engine.searchAgain(engine.missed.map(\.record)) } label: {
                    if engine.searchingAgain {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Searching…") }
                    } else {
                        Text("Search Again")
                    }
                }
                    .glassButton().disabled(engine.busy || engine.searchingAgain)
                    .help("Look for these albums in Apple Music now")
            }
            if open {
                ScrollView {  // a long list scrolls instead of pushing Review off the window
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(engine.missed, id: \.record.key) { m in
                        HStack(spacing: 10) {
                            Sleeve(artwork: m.record.artworkURL(size: 80), size: 28)
                            Text(verbatim: m.record.key.album).lineLimit(1)
                            Text(verbatim: m.record.displayArtist).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            if m.checked > .distantPast {
                                Text("Checked \(m.checked.formatted(.relative(presentation: .named)))")
                                    .foregroundStyle(.tertiary)
                            }
                            Button { withAnimation(.snappy) { engine.dismissMissed(m.record.key) } } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(engine.running)
                                .help("Remove from list: Sleeve stops looking for this album")
                                .accessibilityLabel("Remove from List")
                        }
                        .font(.app(.caption))
                    }
                }
                .padding(.leading, 36)
                }
                .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassPanel(cornerRadius: 14)
    }
}

/// One album in Review's list: box, cover, name, how many songs change, and its language.
struct ReviewListRow: View {
    var record: AlbumRecord
    var failed: Bool
    var current: Bool
    @Binding var selected: Bool
    var open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if !record.changes.isEmpty && !record.written {
                Toggle("Select \(record.key.album)", isOn: $selected).labelsHidden().toggleStyle(.checkbox)
            }
            Button(action: open) { HStack(spacing: 10) {
            CachedImage(url: record.artworkURL(size: 80)) { Color.secondary.opacity(0.2) }
                .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 1) {
                Text(record.key.album).lineLimit(1)
                Text(plain(AttributedString(localized: "^[\(record.changes.count) track](inflect: true)")))
                    .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 4)
            if failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.alert).help("Not written") }
            if let region = record.region { Badge(text: "\(region.rawValue.uppercased())", color: region.color) }
            }
            .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? .isSelected : [])
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(current ? Theme.accent.opacity(0.3) : .clear))
    }
}

struct AlbumRow: View {
    var record: AlbumRecord
    var failure: String? = nil
    @Binding var selected: Bool
    var focused = false
    var showAll = false
    var onTap: () -> Void = {}

    var accent: Color? { record.region?.color }
    var selectable: Bool { !record.changes.isEmpty && !record.written }
    var weak: Bool { !record.changes.isEmpty && !record.isConfident && record.status != .partial }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if selectable {
                Toggle("Select \(record.key.album)", isOn: $selected).labelsHidden().toggleStyle(.checkbox).padding(.top, 24)
            }
            Sleeve(artwork: record.artworkURL(size: 200), size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.key.album).font(.app(.headline)).lineLimit(2)
                    Spacer(minLength: 8)
                    badges
                }
                Text(record.displayArtist).font(.app(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                // what a badge means, on screen rather than only in a tooltip
                if record.status == .partial {
                    note("Some songs couldn't be matched or aren't sold in the store the names come from, so album name and album artist stay as they are", "square.dashed", .gray)
                } else if weak {
                    note("Weak evidence for the language: look before writing", "eye", .yellow)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.app(.callout)).foregroundStyle(Theme.alert).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !record.changes.isEmpty {
                    ChangeList(set: ChangeSet(record.changes, songCount: record.memberIDs.count, members: record.members),
                               accent: { _ in accent }, showAll: showAll).padding(.top, 8)
                }
            }
        }
        .padding(14)
        .card(tint: selected ? Theme.accent : nil)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.accent, lineWidth: 2).opacity(focused ? 1 : 0))
        .opacity(record.written ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    func note(_ text: LocalizedStringKey, _ icon: String, _ color: Color) -> some View {
        Label(text, systemImage: icon).font(.app(.caption)).foregroundStyle(color).padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder var badges: some View {
        HStack(spacing: 5) {
            if let region = record.region { Badge(text: "\(region.rawValue.uppercased())", color: region.color) }
            if record.status == .partial { Badge(text: "Partial", color: Theme.neutral) }
            if weak { Badge(text: "Check", color: Theme.amber) }
            if failure != nil { Badge(text: "Not written", color: Theme.bad) }
            if record.written { Badge(text: "Written", color: Theme.good) }
            if record.changes.isEmpty { Text(record.status.localizedLabel).font(.app(.caption)).foregroundStyle(.secondary) }
        }
        .fixedSize()
    }
}

/// One artist in a write in History: covers, counts, and the artist name change when every album has the same
/// one. A click shows or hides the albums.
struct ArtistRow: View {
    var name: String
    var covers: [URL?]
    var detail: String
    var changes: [TrackChange]
    var open: Bool
    var onOpen: () -> Void

    var body: some View {
        let renames = Set(changes.compactMap { c in c.after[.artist].map { "\(c.before[.artist] ?? "") → \($0)" } })
        Button(action: onOpen) {
        HStack(spacing: 14) {
            ZStack(alignment: .leading) {
                ForEach(Array(covers.prefix(3).enumerated().reversed()), id: \.offset) { i, url in
                    Sleeve(artwork: url, size: 44).offset(x: CGFloat(i) * 14)
                }
            }
            .padding(.trailing, CGFloat(min(covers.count, 3) - 1) * 14)  // offsets don't take room: the covers behind do
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.app(.headline)).lineLimit(1)
                Text(detail).font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                if renames.count == 1, let rename = renames.first {
                    Text(rename).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.app(.caption).weight(.semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .padding(12)
        .card()
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(open ? "Hides the albums" : "Shows the albums")
    }
}

/// An album's changes as they're shown: what changes on every song alike, once, then each song's own changes.
struct ChangeSet {
    var album: [(Field, String, String)]
    var songs: [(change: TrackChange, fields: [Field], number: Int?)]

    /// `songCount`: songs on the album; an artist change on all of them that's the same everywhere counts as the album's.
    init(_ changes: [TrackChange], songCount: Int, members: [Member]?) {
        let artist = changes.compactMap { c in c.after[.artist].map { [c.before[.artist] ?? "", $0] } }
        let albumWideArtist = artist.count == songCount && artist.count > 1 && Set(artist).count == 1
        album = [Field.album, .albumArtist, .artist].compactMap { f in
            guard f != .artist || albumWideArtist,
                  let c = changes.first(where: { $0.after[f] != nil }), let after = c.after[f] else { return nil }
            return (f, c.before[f] ?? "", after)
        }
        let at = Dictionary((members ?? []).map { ($0.id, ($0.disc, $0.track)) }, uniquingKeysWith: { a, _ in a })
        songs = changes
            .map { c in (c, [Field.name, .artist].filter { c.after[$0] != nil && ($0 != .artist || !albumWideArtist) }) }
            .filter { !$0.1.isEmpty }
            .sorted { (at[$0.0.persistentID] ?? (0, 0)) < (at[$1.0.persistentID] ?? (0, 0)) }
            .map { c, f in (c, f, at[c.persistentID].flatMap { $0.1 > 0 ? $0.1 : nil }) }
    }
}

/// The album's lines, then a table of songs with the old names in one column and the new in the next, so long
/// lists scan down each column. Long albums show their first few songs until expanded.
struct ChangeList: View {
    var set: ChangeSet
    var accent: (String?) -> Color?  // by song ID; nil asks for the album lines
    var showAll = false  // Review's detail has the room for every song
    @State private var expanded = false
    static let collapsed = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(set.album, id: \.0) { f, before, after in
                ChangeLine(label: f.localizedLabel, before: before, after: after, accent: accent(nil))
            }
            if !set.album.isEmpty && !set.songs.isEmpty { Divider().opacity(0.4) }
            let shown = expanded || showAll ? set.songs : Array(set.songs.prefix(Self.collapsed))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(shown, id: \.change.persistentID) { s in
                    let c = s.change, tint = accent(c.persistentID)
                    GridRow {
                        Text(s.number.map { String(format: "%02d", $0) } ?? "–").font(.app(.caption).monospacedDigit()).foregroundStyle(.tertiary)
                            .gridColumnAlignment(.trailing)
                        if let after = c.after[.name], s.fields.contains(.name) {
                            old(c.before[.name] ?? "").frame(maxWidth: .infinity, alignment: .leading)
                            arrow(tint)
                            new(after)
                        } else {
                            Text(c.title ?? c.before[.name] ?? String(localized: "Untitled song"))
                                .frame(maxWidth: .infinity, alignment: .leading).gridCellColumns(3)
                        }
                    }
                    if let after = c.after[.artist], s.fields.contains(.artist) {
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Field.artist.localizedLabel.uppercased()).font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                                old(c.before[.artist] ?? "")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            arrow(tint)
                            new(after)
                        }
                        .font(.app(.callout))
                    }
                }
            }
            // VoiceOver steps from song to song instead of reading the whole table as one
            .accessibilityRepresentation {
                VStack { ForEach(shown, id: \.change.persistentID) { s in Text(Self.spoken(s.change, s.fields, s.number)) } }
            }
            if set.songs.count > Self.collapsed && !showAll {
                Button(expanded ? "Show fewer" : "Show all \(set.songs.count) tracks") {
                    withAnimation(.snappy) { expanded.toggle() }
                }
                .buttonStyle(.plain).font(.app(.caption).weight(.medium)).foregroundStyle(.secondary)  // link blue fades on the background
            }
        }
    }
    static func spoken(_ c: TrackChange, _ fields: [Field], _ number: Int?) -> String {
        let title = c.title ?? c.before[.name] ?? String(localized: "Untitled song")
        let changes = fields.map { f in String(localized: "\(f.localizedLabel): \(c.before[f] ?? "") becomes \(c.after[f] ?? "")") }
        return ([number.map { "\($0)" }, fields.contains(.name) ? nil : title] + changes).compactMap { $0 }.joined(separator: ", ")
    }

    // the two name columns share the width, so a long name wraps in its own column and its row gets the height it needs
    func old(_ s: String) -> some View { Text(s).foregroundStyle(.secondary).strikethrough(color: .secondary) }
    func new(_ s: String) -> some View { Text(s).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading) }
    func arrow(_ tint: Color?) -> some View { Image(systemName: "arrow.right").font(.app(.caption2)).foregroundStyle(tint ?? .secondary) }
}

/// One field's old and new value; wraps onto two lines when the row is too narrow.
struct ChangeLine: View {
    var label: String
    var before: String
    var after: String
    var accent: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased()).font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                .frame(width: TextSize.of(92), alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { old; arrow; new }
                VStack(alignment: .leading, spacing: 2) { old; HStack(alignment: .firstTextBaseline, spacing: 6) { arrow; new } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(before) becomes \(after)")
    }
    var old: some View { Text(before).foregroundStyle(.secondary).strikethrough(color: .secondary) }
    var arrow: some View { Image(systemName: "arrow.right").font(.app(.caption2)).foregroundStyle(accent ?? .secondary) }
    var new: some View { Text(after).fontWeight(.semibold) }
}

struct Badge: View {
    var text: LocalizedStringKey
    var color: Color
    var body: some View {
        Text(text).font(.app(.caption2).weight(.bold)).lineLimit(1).fixedSize().padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(.white).glassCapsule(tint: color)
    }
}
