import SleeveCore
import SwiftUI

/// Artists whose songs carry names in more than one language: one card each, to pick the name to keep.
struct ArtistsView: View {
    @Environment(Engine.self) private var engine
    @AppStorage(SettingsView.tabKey) private var settingsTab = "general"
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let groups = engine.openArtistGroups
        Group {
            if groups.isEmpty {
                ContentUnavailableView {
                    Label(engine.artistsChecked == nil ? "Find artists with two names" : "Every artist has one name", systemImage: "person.2")
                } description: {
                    Text(engine.artistsChecked == nil
                         ? "Check your library for artists whose songs use names in different languages, like GorDoN and 國蛋. You choose the name to keep, and later runs keep it too."
                         : "No artist in your library goes by more than one name.")
                } actions: {
                    checkButton(prominent: true)
                    if !engine.artistChoices.isEmpty {
                        Button { settingsTab = "memory"; openSettings() } label: { Label("Show Kept Names", systemImage: "brain") }
                            .glassButton(prominent: false)
                            .help("Names you kept are listed in Settings → Memory")
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        header(groups.count)
                        VStack(spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.element) { i, g in
                                if i > 0 { Divider().padding(.leading, 72) }
                                ArtistLine(group: g)
                            }
                        }
                        .card()
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Duplicate artists")
    }

    func header(_ count: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) artist](inflect: true) with more than one name").font(.app(.headline))
                if let date = engine.artistsChecked {
                    Text("Checked \(date.formatted(.relative(presentation: .named))). Pick the name to keep on each row.")
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            checkButton(prominent: false)
        }
        .padding(.horizontal, 4)
    }

    func checkButton(prominent: Bool) -> some View {
        Button { Task { await engine.findArtists() } } label: {
            if engine.checkingArtists {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking Artists…") }
            } else {
                Label(engine.artistsChecked == nil ? "Check Artists" : "Check Again", systemImage: "magnifyingglass")
            }
        }
        .glassButton(prominent: prominent).disabled(engine.busy)
        .help(engine.busy && !engine.checkingArtists ? "Wait for the current run or write to finish"
                                                     : "Read your library and look up its artists in the Apple Music catalog")
    }
}

/// One artist's names as a switch, each with the stores it comes from and how many songs use it, the artist's
/// Apple Music picture first. The name you keep goes on every song, and runs keep it.
struct ArtistLine: View {
    @Environment(Engine.self) private var engine
    var group: ArtistGroup
    @State private var picked: String?
    @State private var plan: Engine.RenamePlan?  // asks before renaming

    var chosen: String? { engine.artistChoices.first { group.names.contains($0.keep) }?.keep }
    var keep: String { picked ?? chosen ?? group.names[0] }
    var toRename: Int { group.names.filter { $0 != keep }.reduce(0) { $0 + (group.songs[$1] ?? 0) } }
    /// The kept name's source with an ID first, then any other name's.
    var photoSource: ArtistSource? {
        let all = group.sources ?? [:]
        return ([keep] + group.names).lazy.compactMap { all[$0] }.first { $0.artistId != nil }
    }

    static func storeLabel(_ store: String) -> String {
        switch store {
        case "tw": String(localized: "Taiwan")
        case "jp": String(localized: "Japan")
        case "us": String(localized: "US")
        default: store.uppercased()
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                who.frame(width: 250, alignment: .leading)
                Spacer(minLength: 8)
                HStack(spacing: 2) {
                    ForEach(group.names, id: \.self) { name in option(name).frame(width: 170) }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
                keepButton
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) { who; Spacer(minLength: 8); keepButton }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 2)], spacing: 2) {
                    ForEach(group.names, id: \.self) { name in option(name) }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .task(id: photoSource) { if let src = photoSource { await engine.loadArtistPhoto(src) } }
        .confirmationDialog(plain(AttributedString(localized: "Rename ^[\(plan?.after.count ?? 0) song](inflect: true) to \(plan?.keep ?? "")?")),
                            isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })) {
            Button("Rename") {
                guard let p = plan else { return }
                plan = nil
                Task { await engine.keepArtist(group, keep: p.keep, plan: p) }
            }
        } message: {
            Text(Self.planDetail(plan))
        }
    }

    /// The artist's picture, the name to keep and what keeping it does.
    var who: some View {
        let photo = photoSource?.artistId.flatMap { engine.artistPhotos[$0] }
        return HStack(spacing: 14) {
            CachedImage(url: photo) {
                Image(systemName: "person.fill").font(.app(size: 18)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.08))
            }
            .frame(width: 44, height: 44).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(keep).font(.app(.headline)).lineLimit(1)
                    if let chosen { Badge(text: "Keeping \(chosen)", color: Theme.good) }
                }
                Text(toRename > 0 ? plain(AttributedString(localized: "^[\(toRename) song](inflect: true) to rename"))
                                  : String(localized: "Every song uses \(keep)"))
                    .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    var keepButton: some View {
        Button("Keep") {
            let keep = keep
            Task {
                guard toRename > 0 else { await engine.keepArtist(group, keep: keep); return }
                guard let p = await engine.renamePlan(group, keep: keep) else { return }
                if p.after.isEmpty { await engine.keepArtist(group, keep: keep) } else { plan = p }
            }
        }
            .glassButton(prominent: true).disabled(engine.busy || (toRename == 0 && chosen == keep))
            .help(toRename > 0 ? plain(AttributedString(localized: "^[\(toRename) song](inflect: true) will be renamed to \(keep). A backup is saved in History first."))
                               : String(localized: "Later runs keep \(keep)"))
    }

    /// What the rename touches besides the artist: names that credit the artist in a featuring part.
    static func planDetail(_ plan: Engine.RenamePlan?) -> String {
        guard let plan else { return "" }
        var parts: [String] = []
        if plan.titles > 0 { parts.append(plain(AttributedString(localized: "^[\(plan.titles) song name](inflect: true) with the artist in “feat.” change too."))) }
        if plan.albums > 0 { parts.append(plain(AttributedString(localized: "^[\(plan.albums) album name](inflect: true) with the artist in “feat.” change too."))) }
        parts.append(String(localized: "A backup is saved in History first."))
        return parts.joined(separator: " ")
    }

    func option(_ name: String) -> some View {
        let on = name == keep
        let stores = (group.sources?[name]?.stores ?? []).map(Self.storeLabel)
        return Button { picked = name } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(on ? .semibold : .regular).lineLimit(1)
                Text(verbatim: (stores.isEmpty ? String(localized: "Your library") : stores.joined(separator: ", "))
                     + " · " + plain(AttributedString(localized: "^[\(group.songs[name] ?? 0) song](inflect: true)")))
                    .font(.app(.caption2)).opacity(0.75).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Theme.accent : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
