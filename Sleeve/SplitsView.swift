import SleeveCore
import SwiftUI

struct SplitsView: View {
    @Environment(Engine.self) private var engine

    /// The three ways an album ends up shown more than once, each its own section.
    enum Kind: CaseIterable {
        case names, filed, copies
        static func of(_ group: [AlbumRecord]) -> Kind {
            Set(group.map(\.key)).count == 1 ? .filed : Planner.duplicates(group) != nil ? .copies : .names
        }
        var title: String {
            switch self {
            case .names: String(localized: "Different names")
            case .filed: String(localized: "Filed twice")
            case .copies: String(localized: "Your files and Apple Music")
            }
        }
        var detail: String {
            switch self {
            case .names: String(localized: "The same album with names that differ a little, so Music shows each name as an album. You can undo a merge from History.")
            case .filed: String(localized: "Every song has the same names, but Music keeps the songs as separate albums. Rejoining them changes no names, so there is nothing to undo.")
            case .copies: String(localized: "Songs that are in your library both as your own files and as Apple Music copies. Deleting copies can't be undone.")
            }
        }
    }

    var body: some View {
        let groups = engine.splits
        Group {
            if groups.isEmpty {
                ContentUnavailableView {
                    Label(engine.splitsChecked == nil ? "Find split albums" : "No split albums", systemImage: "square.split.2x1")
                } description: {
                    Text(engine.splitsChecked == nil
                         ? "Check your library for albums that Music shows more than once: the same album under names that differ, or your own files next to Apple Music copies. You choose the one to merge into."
                         : "Music shows every album in your library once.")
                } actions: {
                    checkButton(prominent: true)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        header(groups.count)
                        ForEach(Kind.allCases, id: \.self) { kind in
                            let mine = groups.filter { Kind.of($0) == kind }
                            if !mine.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "\(kind.title) · \(mine.count)").font(.app(.title3).weight(.semibold))
                                    Text(verbatim: kind.detail).font(.app(.callout)).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 4).padding(.top, 14)
                                ForEach(mine, id: \.first!.key) { group in SplitGroupCard(group: group) }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Split albums")
    }

    func header(_ count: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) album](inflect: true) shown more than once").font(.app(.headline))
                if let date = engine.splitsChecked {
                    Text("Checked \(date.formatted(.relative(presentation: .named))). Pick the album to merge into on each card.")
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            checkButton(prominent: false)
        }
        .padding(.horizontal, 4)
    }

    /// Reads the whole library, so it waits for a run or write to finish.
    func checkButton(prominent: Bool) -> some View {
        Button { Task { await engine.findSplits() } } label: {
            if engine.checkingSplits {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking Library…") }
            } else {
                Label(engine.splitsChecked == nil ? "Check Library" : "Check Again", systemImage: "magnifyingglass")
            }
        }
        .glassButton(prominent: prominent).disabled(engine.busy)
        .help(engine.busy && !engine.checkingSplits ? "Wait for the current run or write to finish"
                                                    : "Read your library and find albums that Music shows more than once")
    }

    /// Names that look the same can differ by spaces at either end: show those spaces.
    static func visible(_ s: String) -> String {
        let core = s.trimmingCharacters(in: .whitespaces)
        guard core != s, let start = s.range(of: core) else { return s }
        let mark = { (part: Substring) in String(repeating: "␣", count: part.count) }
        return mark(s[..<start.lowerBound]) + core + mark(s[start.upperBound...])
    }

    /// The album artist is half of what makes Music see an album, so it's shown even when empty.
    static func albumArtist(_ r: AlbumRecord) -> String {
        r.key.albumArtist.isEmpty ? String(localized: "No album artist (\(r.displayArtist))")
                                  : String(localized: "Album artist: \(visible(r.key.albumArtist))")
    }
}

/// One split group: the names side by side with what differs between them marked, one name to pick and a
/// preview of the album after merging. When the split is the same songs twice (your own files and Apple Music
/// copies), it offers to delete one of the two,
/// since giving them one name would list every song twice. When the names are the same and Music still files the
/// songs as two albums, it offers to rejoin them instead.
struct SplitGroupCard: View {
    @Environment(Engine.self) private var engine
    var group: [AlbumRecord]
    @State private var confirmDelete = false
    @State private var confirmChange = false  // Merge or Rejoin
    @State private var picked: AlbumKey?

    /// The name with the most songs, unless you picked another.
    var keep: AlbumRecord { group.first { $0.key == picked } ?? group.max { $0.memberIDs.count < $1.memberIDs.count } ?? group[0] }

    /// Same names, filed by Music as more than one album.
    var filedTwice: Bool { Set(group.map(\.key)).count == 1 }

    var body: some View {
        if filedTwice { rejoinCard } else { mergeCard }
    }

    var rejoinCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Sleeve(artwork: group[0].artworkURL(size: 200), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Same names, filed as \(group.count) albums").font(.app(.headline))
                    Text("Every song has the same album and album artist, but Music keeps them as separate albums. Rejoin renames the album for a moment and back, so Music files the songs as one album.")
                        .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(group.enumerated()), id: \.offset) { i, r in
                    if i > 0 { Divider().padding(.leading, 12) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(SplitsView.visible(r.key.album))
                            Text(SplitsView.albumArtist(r)).font(.app(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(plain(AttributedString(localized: "^[\(r.memberIDs.count) track](inflect: true)")))
                            .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
            .glassPanel(cornerRadius: 12)
            if TrackColumns.knows(group) { TrackColumns(group: group, picked: nil) }
            HStack(spacing: 12) {
                Spacer()
                separateButton
                Button("Rejoin…") { confirmChange = true }
                    .glassButton(prominent: true).disabled(engine.busy)
                    .help("The names stay as they are")
            }
        }
        .padding(16)
        .card()
        .confirmationDialog(plain(AttributedString(localized: "Rejoin ^[\(group.reduce(0) { $0 + $1.memberIDs.count }) song](inflect: true) as one album?")), isPresented: $confirmChange) {
            Button("Rejoin") { Task { await engine.rejoin(group) } }
        } message: {
            Text("Sleeve adds “(Sleeve)” to the album name and takes it off again. Leave Music open until it's done.")
        }
    }

    var separateButton: some View {
        Button("Keep Separate") { engine.keepApart(group) }
            .glassButton(prominent: false).disabled(engine.busy)
            .help("These are different albums. Check Library won't list them together again.")
    }

    var mergeCard: some View {
        let dup = Planner.duplicates(group)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Sleeve(artwork: (group.first { $0.artwork != nil } ?? group[0]).artworkURL(size: 200), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(dup == nil ? "One album, \(group.count) names" : "Same songs twice").font(.app(.headline))
                    Text(dup.map { "Your library has ^[\($0.own.count) song](inflect: true) both as your own files and as Apple Music copies, so Music shows two albums. Delete one of the copies to fix it." }
                         ?? "Music shows these as separate albums because their names differ. Pick the album to merge into; the differences are marked.")
                        .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(group.enumerated()), id: \.element.key) { i, r in
                    if i > 0 { Divider().padding(.leading, 36) }
                    nameRow(r)
                }
            }
            .glassPanel(cornerRadius: 12)
            if dup == nil && TrackColumns.knows(group) { TrackColumns(group: group, picked: keep.key) }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("After merging").font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary).textCase(.uppercase)
                    Text(verbatim: "\(SplitsView.visible(keep.key.album)) · \(SplitsView.albumArtist(keep)) · \(plain(AttributedString(localized: "^[\(group.reduce(0) { $0 + $1.memberIDs.count }) track](inflect: true)")))")
                        .font(.app(.callout)).lineLimit(2)
                    if dup != nil {
                        Label("Every doubled song would then be listed twice in one album", systemImage: "exclamationmark.triangle.fill")
                            .font(.app(.caption)).foregroundStyle(.secondary).symbolRenderingMode(.multicolor)
                    }
                }
                Spacer(minLength: 8)
                if let dup {
                    Button("Delete Copies…", role: .destructive) { confirmDelete = true }
                        .glassButton(prominent: true).tint(.red).disabled(engine.busy)
                        .help("Delete \(dup.own.count) of the doubled songs")
                }
                separateButton
                Button("Merge…") { confirmChange = true }
                    .glassButton(prominent: dup == nil).disabled(engine.busy)
                    .help("Give every song the picked name. A backup is saved in History first.")
            }
        }
        .padding(16)
        .card()
        .confirmationDialog(plain(AttributedString(localized: "Merge ^[\(group.reduce(0) { $0 + $1.memberIDs.count }) song](inflect: true) into \(keep.key.album)?")), isPresented: $confirmChange) {
            Button("Merge") { Task { await engine.merge(group, keep: keep) } }
        } message: {
            Text("Every song gets this album name and album artist. A backup is saved in History first.")
        }
        .confirmationDialog("Which copies should Sleeve delete?", isPresented: $confirmDelete) {
            if let dup {
                Button(plain(AttributedString(localized: "Delete ^[\(dup.own.count) song](inflect: true) from your own files")), role: .destructive) {
                    Task { await engine.deleteCopies(dup.own) }
                }
                Button(plain(AttributedString(localized: "Delete ^[\(dup.appleMusic.count) Apple Music copy](inflect: true)")), role: .destructive) {
                    Task { await engine.deleteCopies(dup.appleMusic) }
                }
            }
        } message: {
            Text(verbatim: (dup.map { songList($0.own) } ?? "") + "\n\n"
                 + String(localized: "Deleted songs leave your library and every playlist, with their play counts and ratings. Your own files are also removed from iCloud Music Library on your other devices. This can't be undone from History."))
        }
    }

    /// The doubled songs by name, for the delete confirmation: the same songs whichever copy goes.
    func songList(_ ids: [String]) -> String {
        let byID = Dictionary(group.flatMap { $0.members ?? [] }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let songs = ids.compactMap { byID[$0] }.sorted { ($0.disc, $0.track) < ($1.disc, $1.track) }
        var lines = songs.prefix(12).map { "\($0.track). \($0.title ?? engine.songName($0.id) ?? "")" }
        if songs.count > 12 { lines.append(plain(AttributedString(localized: "and ^[\(songs.count - 12) more song](inflect: true)"))) }
        return lines.joined(separator: "\n")
    }

    func nameRow(_ r: AlbumRecord) -> some View {
        let on = r.key == keep.key
        return Button { picked = r.key } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(on ? Theme.accent : .secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.marked(r.key.album, among: group.map(\.key.album))).fontWeight(on ? .semibold : .regular)
                    Text(r.key.albumArtist.isEmpty ? AttributedString(SplitsView.albumArtist(r))
                         : AttributedString(localized: "Album artist: ") + Self.marked(r.key.albumArtist, among: group.map(\.key.albumArtist)))
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let kind = Self.kind(r) { Badge(text: kind, color: Theme.neutral) }
                Text(plain(AttributedString(localized: "^[\(r.memberIDs.count) track](inflect: true)")))
                    .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The part of `s` that differs from the other names, on a colored block; spaces at either end made visible.
    static func marked(_ s: String, among all: [String]) -> AttributedString {
        let v = SplitsView.visible(s), others = all.map(SplitsView.visible)
        guard Set(others).count > 1 else { return AttributedString(v) }
        let chars = Array(v), rest = others.map(Array.init)
        var pre = 0
        while pre < chars.count, rest.allSatisfy({ $0.count > pre && $0[pre] == chars[pre] }) { pre += 1 }
        var suf = 0
        while suf < chars.count - pre, rest.allSatisfy({ $0.count - suf > pre && $0[$0.count - 1 - suf] == chars[chars.count - 1 - suf] }) { suf += 1 }
        var out = AttributedString(String(chars[..<pre]))
        var mid = AttributedString(String(chars[pre..<(chars.count - suf)]))
        mid.backgroundColor = Theme.mark
        mid.foregroundColor = .black
        out += mid
        out += AttributedString(String(chars[(chars.count - suf)...]))
        return out
    }

    /// Whether a copy is all Apple Music or all your own files; nil when mixed or unknown.
    static func kind(_ r: AlbumRecord) -> LocalizedStringKey? {
        guard let m = r.members, !m.isEmpty, m.allSatisfy({ $0.cloud != nil }) else { return nil }
        if m.allSatisfy(\.isAppleMusic) { return "Apple Music" }
        if m.allSatisfy({ !$0.isAppleMusic }) { return "Your files" }
        return nil
    }
}

/// Each copy's tracklist side by side, one row per track number: a song where that copy has it, a dash where it
/// doesn't, so songs filed apart read as two lists that fill each other's gaps. The picked copy's column heading
/// takes the accent, so it matches the picked name above.
struct TrackColumns: View {
    @Environment(Engine.self) private var engine
    var group: [AlbumRecord]
    var picked: AlbumKey?
    @State private var expanded = false
    static let collapsed = 6

    /// Only albums whose track numbers Sleeve knows get the lists.
    static func knows(_ group: [AlbumRecord]) -> Bool { group.allSatisfy { ($0.members ?? []).contains { $0.track > 0 } } }

    func title(_ r: AlbumRecord, _ m: Member) -> String {
        let id = m.id
        return engine.songName(id) ?? m.title ?? r.changes.first { $0.persistentID == id }.flatMap { $0.title ?? $0.before[.name] }
            ?? String(localized: "Untitled song")
    }

    var body: some View {
        let held = group.map { r in
            Dictionary((r.members ?? []).filter { $0.track > 0 }.map { ([$0.disc, $0.track], title(r, $0)) }, uniquingKeysWith: { a, _ in a })
        }
        let last = Dictionary(held.flatMap(\.keys).map { ($0[0], $0[1]) }, uniquingKeysWith: max)
        let rows = last.keys.sorted().flatMap { d in (1...last[d]!).map { [d, $0] } }, discs = last.count
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(group.indices, id: \.self) { i in
                        let on = picked != nil && group[i].key == picked
                        Text(verbatim: String(localized: "Album \(i + 1)") + " · " + plain(AttributedString(localized: "^[\(held[i].count) track](inflect: true)")))
                            .font(.app(.caption).weight(.semibold)).foregroundStyle(on ? Theme.accentText : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                ForEach(expanded ? rows : Array(rows.prefix(Self.collapsed)), id: \.self) { slot in
                    GridRow {
                        Text(discs > 1 ? "\(slot[0])-\(slot[1])" : "\(slot[1])")
                            .font(.app(.caption).monospacedDigit()).foregroundStyle(.tertiary).gridColumnAlignment(.trailing)
                        ForEach(group.indices, id: \.self) { i in
                            Group {
                                if let t = held[i][slot] { Text(t).lineLimit(1) } else { Text(verbatim: "—").foregroundStyle(.quaternary) }
                            }
                            .font(.app(.callout))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            if rows.count > Self.collapsed {
                Button(expanded ? "Show fewer" : "Show all \(rows.count) tracks") { withAnimation(.snappy) { expanded.toggle() } }
                    .buttonStyle(.plain).font(.app(.caption).weight(.medium)).foregroundStyle(.secondary)
            }
        }
    }
}
