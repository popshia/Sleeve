import SleeveCore
import SwiftUI

struct HistoryView: View {
    enum Layout: String { case writes, albums }

    /// A write's albums by artist, artists by name, as on the Review page.
    static func byArtist(_ albums: [HistoryAlbum]) -> [(name: String, albums: [HistoryAlbum])] {
        let groups = Dictionary(grouping: albums, by: \.artist)
        return groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, groups[$0]!) }
    }
    struct Target { var backup: Backup; var album: HistoryAlbum? }

    @Environment(Engine.self) private var engine
    @AppStorage("historyLayout") private var layout = Layout.writes
    @State private var expanded: Set<String> = []
    @State private var openArtists: Set<String> = []  // "<backup file>|<artist>": every artist starts closed
    @State private var restoring: Target?

    var body: some View {
        Group {
            if engine.history.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock", description: Text("Every write saves the old names here first."))
            } else {
                ScrollView {
                    // every album is its own row of the lazy stack, so a big write only lays out what's on screen
                    LazyVStack(spacing: 10) {
                        switch layout {
                        case .writes:
                            ForEach(engine.history) { b in
                                BackupRow(backup: b, expanded: expanded.contains(b.id), restoring: $restoring) {
                                    if expanded.remove(b.id) == nil { expanded.insert(b.id) }
                                }
                                if expanded.contains(b.id) {
                                    ForEach(Self.byArtist(engine.historyAlbums(b)), id: \.name) { artist, albums in
                                        let id = b.id + "|" + artist, open = openArtists.contains(id)
                                        let changes = albums.flatMap(\.changes)
                                        ArtistRow(name: artist.isEmpty ? String(localized: "Unknown artist") : artist, covers: albums.map(\.artwork),
                                                  detail: plain(AttributedString(localized: "^[\(albums.count) album](inflect: true) · ^[\(changes.count) track](inflect: true) changed")),
                                                  changes: changes, open: open) {
                                            if openArtists.remove(id) == nil { openArtists.insert(id) }
                                        }
                                        .padding(.leading, 24)
                                        if open {
                                            ForEach(albums) { a in
                                                HistoryAlbumRow(album: a, showDate: false, restoring: $restoring).padding(.leading, 52)
                                            }
                                        }
                                    }
                                }
                            }
                        case .albums:
                            ForEach(engine.history) { b in
                                ForEach(engine.historyAlbums(b)) { a in HistoryAlbumRow(album: a, showDate: true, restoring: $restoring) }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem {
                Picker("Show", selection: $layout) {
                    Text("By write").tag(Layout.writes)
                    Text("By album").tag(Layout.albums)
                }
                .pickerStyle(.segmented)
                .help("List each write as a whole, or every album on its own to restore one at a time")
            }
        }
        .confirmationDialog(restoring?.album.map { String(localized: "Put back the names \($0.title) had before this change?") }
                                ?? String(localized: "Put back the names saved before this change?"),
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            let count = restoring.map { $0.album?.ids.count ?? $0.backup.before.count } ?? 0
            Button(plain(AttributedString(localized: "Restore ^[\(count) track](inflect: true)"))) {
                if let t = restoring { Task { await engine.restore(t.backup, album: t.album) } }
            }
        }
    }
}

/// One write in History: when, how much, and a way to put all of its old names back.
struct BackupRow: View {
    @Environment(Engine.self) private var engine
    var backup: Backup
    var expanded: Bool
    @Binding var restoring: HistoryView.Target?
    var toggle: () -> Void

    /// The albums' names after the write, so the title matches the new side of the renames below.
    var title: String {
        let names = engine.historyAlbums(backup).map(\.title)
        return names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " +\(names.count - 2)" : "")
    }

    /// Every different rename in the write, album names first, then artists, then song titles.
    var renames: [(old: String, new: String)] {
        var seen = Set<String>(), out: [(String, String)] = []
        let ids = backup.after.keys.sorted()
        for f in [Field.album, .albumArtist, .artist, .name] {
            for pid in ids {
                guard let new = backup.after[pid]?[f], let old = backup.before[pid]?[f], old != new,
                      seen.insert(old + "\u{1F}" + new).inserted else { continue }
                out.append((old, new))
            }
        }
        return out
    }

    @ViewBuilder var badges: some View {
        if backup.auto == true {
            Badge(text: "Auto write", color: Theme.good)
                .help("Written without a review: complete albums with clear evidence for the language")
        }
        switch backup.kind {
        case "merge": Badge(text: "Merged albums", color: Theme.neutral).help("Split albums given one name")
        case "rename": Badge(text: "Artist name", color: Theme.neutral).help("An artist name chosen on Duplicate artists")
        case "restore": Badge(text: "Restored", color: Theme.neutral).help("Names put back from an earlier write")
        case "rejoin": Badge(text: "Rejoined", color: Theme.neutral).help("A rejoin that may have left a temporary album name")
        default: EmptyView()
        }
    }

    var date: some View {
        Text(backup.date.formatted(date: .abbreviated, time: .shortened)).font(.app(.caption)).foregroundStyle(.secondary).fixedSize()
    }

    /// One text, so it wraps in a narrow window.
    func counts(more: Int) -> Text {
        var out = Text("^[\(backup.albums.count) album](inflect: true) · ^[\(backup.after.count) track](inflect: true)")
        if more > 0 { out = out + Text(verbatim: " · ") + Text("^[\(more) more change](inflect: true)") }
        if let n = backup.failed?.count, n > 0 { out = out + Text(verbatim: " · ") + Text("^[\(n) track](inflect: true) didn't stick").foregroundStyle(Theme.alert) }
        return out
    }

    var body: some View {
        let renames = renames, shown = renames.prefix(3)
        HStack(alignment: .center, spacing: 14) {
            WriteStatusIcon(failed: backup.failed?.count).frame(width: 22)
            Sleeve(artwork: engine.historyAlbums(backup).lazy.compactMap(\.artwork).first, size: 56)
            VStack(alignment: .leading, spacing: 8) {
                let name = Text(title.isEmpty ? String(localized: "Changed names") : title).font(.app(.headline))
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { name.lineLimit(1).fixedSize(); badges; Spacer(minLength: 8); date }
                    VStack(alignment: .leading, spacing: 4) {
                        name.lineLimit(2)
                        HStack(alignment: .firstTextBaseline, spacing: 8) { badges; date }
                    }
                }
                if !shown.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, r in
                            HStack(spacing: 6) {
                                Text(r.old).strikethrough().foregroundStyle(.secondary).layoutPriority(-1)
                                Image(systemName: "arrow.right").font(.app(.caption2)).foregroundStyle(.tertiary)
                                Text(r.new)
                            }
                            .font(.app(.callout)).lineLimit(1)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(String(localized: "\(r.old) renamed to \(r.new)"))
                        }
                    }
                }
                let counts = self.counts(more: renames.count - shown.count).font(.app(.caption)).foregroundStyle(.secondary)
                let buttons = HStack(spacing: 12) {
                    Button(expanded ? "Hide details" : "Show details", action: toggle).glassButton()
                    Button("Restore All…") { restoring = .init(backup: backup) }.glassButton().disabled(engine.busy)
                        .help("Put back the names these tracks had before this write")
                }.lineLimit(1)
                if backup.open != nil {
                    Label("Interrupted: Sleeve didn't see how this ended, and checks it on the next run", systemImage: "exclamationmark.triangle.fill")
                        .font(.app(.caption)).foregroundStyle(Theme.alert).fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { counts.lineLimit(1).fixedSize(); Spacer(minLength: 8); buttons.fixedSize() }
                    VStack(alignment: .leading, spacing: 8) { counts; buttons }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card(cornerRadius: 14)
        .contextMenu { Button("Restore All…") { restoring = .init(backup: backup) }.disabled(engine.busy) }
    }
}

/// Green when every song of a write kept its new names, red when some didn't; nothing for backups from before
/// Sleeve saved that.
struct WriteStatusIcon: View {
    var failed: Int?
    var body: some View {
        if let failed {
            Image(systemName: failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(failed == 0 ? .green : .red).font(.app(.title3))
                .help(failed == 0 ? Text("Every song kept its new names") : Text("^[\(failed) song](inflect: true) didn't keep the new names"))
        }
    }
}

/// One album of a write: its name changes, its songs on request, and a restore for just this album.
struct HistoryAlbumRow: View {
    @Environment(Engine.self) private var engine
    var album: HistoryAlbum
    var showDate: Bool
    @Binding var restoring: HistoryView.Target?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Sleeve(artwork: album.artwork, size: 44)
                .overlay(alignment: .bottomTrailing) {
                    WriteStatusIcon(failed: album.succeeded.map { $0 ? 0 : album.failed.count })
                        .background(Circle().fill(.black).padding(2)).offset(x: 6, y: 6)
                }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(.app(.headline)).lineLimit(1)
                        Text([album.artist.isEmpty ? nil : album.artist,
                              showDate ? album.backup.date.formatted(date: .abbreviated, time: .shortened) : nil,
                              String(AttributedString(localized: "^[\(album.ids.count) track](inflect: true)").characters)]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Restore…") { restoring = .init(backup: album.backup, album: album) }.glassButton().disabled(engine.busy)
                        .help("Put back the names this album's tracks had before this write")
                }
                if let reason = Set(album.failed.values).sorted().first {
                    Label(album.failed.count == album.ids.count ? reason
                          : String(localized: "\(album.failed.count) of \(album.ids.count) tracks didn't stick. \(reason)"),  // fewer than all, so always tracks
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.app(.callout)).foregroundStyle(Theme.alert).fixedSize(horizontal: false, vertical: true)
                }
                ChangeList(set: ChangeSet(album.changes, songCount: album.ids.count, members: album.members)) { id in
                    id.map { album.failed[$0] != nil ? .red : nil } ?? (album.succeeded == false ? .red : nil)
                }
            }
        }
        .padding(14)
        .card(cornerRadius: 14)
        .contextMenu { Button("Restore…") { restoring = .init(backup: album.backup, album: album) }.disabled(engine.busy) }
    }
}
