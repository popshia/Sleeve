import Foundation
import SleeveCore
import SwiftUI

/// Artists named in more than one language, and the names you keep for them.
extension Engine {
    /// Reads the library and finds artists named in more than one language: from what runs and writes saw (the
    /// names before and after), and from the store each checked album came from next to the US store.
    func findArtists() async {
        guard !busy else { return }
        checkingArtists = true
        defer { checkingArtists = false; phase = String(localized: "Ready") }
        do {
            let tracks = try await music.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            var pairs: [(String, String)] = []
            var sources: [String: ArtistSource] = [:]
            /// A credit from a store: every name in it comes from that store; a credit of one name also gives its ID.
            func source(_ credit: String, _ store: String, _ id: Int? = nil) {
                let names = ArtistNames.split(credit)
                for n in names {
                    var src = sources[n] ?? ArtistSource(stores: [])
                    if !src.stores.contains(store) { src.stores.append(store) }
                    if names.count == 1, src.artistId == nil { src.artistId = id }
                    sources[n] = src
                }
            }
            for r in albums { if let store = r.region?.store { for c in r.changes { for f in [Field.artist, .albumArtist] { if let a = c.after[f] { source(a, store) } } } } }
            let fields: [Field] = [.artist, .albumArtist]
            for c in albums.flatMap(\.changes) { for f in fields { if let a = c.before[f], let b = c.after[f] { pairs += ArtistNames.pairs(a, b) } } }
            for b in history { for (pid, after) in b.after { for f in fields { if let x = b.before[pid]?[f], let y = after[f] { pairs += ArtistNames.pairs(x, y) } } } }
            let found = albums.filter { $0.collectionId != nil && $0.region != nil }
            let local = { (store: String) in found.filter { ($0.region == .jp ? "jp" : "tw") == store }.compactMap(\.collectionId) }
            phase = String(localized: "Looking up artists in the Apple Music catalog…")
            let us = try await catalog.albumTracks(found.compactMap(\.collectionId), store: "us")
            for r in us.values.joined() { if let a = r.artistName { source(a, "us", r.artistId) } }
            for store in ["tw", "jp"] {
                for (cid, rows) in try await catalog.albumTracks(local(store), store: store) {
                    for r in rows { if let a = r.artistName { source(a, store, r.artistId) } }
                    let names = Dictionary((us[cid] ?? []).compactMap { r in r.trackId.flatMap { id in r.artistName.map { (id, $0) } } },
                                           uniquingKeysWith: { a, _ in a })
                    for r in rows { if let id = r.trackId, let a = r.artistName, let b = names[id] { pairs += ArtistNames.pairs(b, a) } }
                }
            }
            let all = pairs
            artistGroups = await Task.detached { ArtistNames.groups(pairs: all, library: tracks) }.value.map { g in
                var g = g
                g.sources = sources.filter { g.names.contains($0.key) }
                return g
            }
            artistsChecked = Date()
            defaults.set(artistsChecked, forKey: Pref.artistsChecked)
            save(artistGroups, "artistGroups.json")
            log("artist check: \(artistGroups.count) artists with more than one name among \(tracks.count) songs")
        } catch {
            report(error)
        }
    }

    /// What keeping `keep` would change: every song that uses another of the artist's names, read from Music now.
    struct RenamePlan {
        var keep: String
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        var titles: Int { after.values.filter { $0[.name] != nil }.count }
        var albums: Int { Set(after.compactMap { $0.value[.album] }).count }
    }

    func renamePlan(_ group: ArtistGroup, keep: String) async -> RenamePlan? {
        guard !busy else { return nil }
        planning = true
        defer { planning = false }
        do {
            let tracks = try await music.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            let map = Dictionary(group.names.filter { $0 != keep }.map { ($0, keep) }, uniquingKeysWith: { a, _ in a })
            let (before, after) = await Task.detached { ArtistNames.renames(in: tracks, map) }.value
            let plan = RenamePlan(keep: keep, after: after, before: before)
            return plan
        } catch {
            report(error)
            return nil
        }
    }

    /// Keeps `keep` for this artist in later runs and, with a plan, gives its songs that name now, after a backup.
    func keepArtist(_ group: ArtistGroup, keep: String, plan: RenamePlan? = nil) async {
        guard !busy else { return }
        let others = group.names.filter { $0 != keep }
        artistChoices.removeAll { c in group.names.contains(c.keep) || c.others.contains(where: group.names.contains) }
        artistChoices.append(ArtistChoice(keep: keep, others: others))
        save(artistChoices, "artists.json")
        share()
        writing = true
        defer { writing = false }
        if let plan, !plan.after.isEmpty {
            let known = Dictionary(albums.flatMap { r in r.memberIDs.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
            var labels: [String: AlbumRecord] = [:]
            for (pid, a) in plan.after {
                guard let t = tracksByID[pid] else { continue }
                let key = AlbumKey(album: a[.album] ?? t.album, albumArtist: a[.albumArtist] ?? t.albumArtist)
                labels[pid] = known[pid] ?? AlbumRecord(key: key, displayArtist: keep, status: .noChange)
            }
            let parts = Dictionary(grouping: plan.after.keys) { tracksByID[$0]?.albumKey }.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
            let ok = await apply(after: plan.after, before: plan.before, parts: parts, albums: Array(Set(labels.values.map(\.key.album))), labels: labels, kind: .rename)
            log("keep artist name \(keep) for \(others): \(ok.count) of \(plan.after.count) songs")
            reportMissed(ok, of: plan.after)
            let keys = Set(ok.compactMap { tracksByID[$0]?.albumKey })
            await rejoinSplit(Set(tracksByID.values.filter { keys.contains($0.albumKey) }.map(\.persistentID)))
        }
        settleKeptNames()
        let now = Array(tracksByID.values)
        guard !now.isEmpty else { return }  // nothing read: the counts stay as the last check found them
        let counts = await Task.detached { ArtistNames.songCounts(now) }.value
        artistGroups = artistGroups.map { g in
            guard g.names.contains(keep) else { return g }
            var g = g
            for n in g.names { g.songs[n] = counts[n] ?? 0 }
            return g
        }
        save(artistGroups, "artistGroups.json")
    }

    /// Suggestions waiting for you lose the names you chose not to keep; albums left with nothing to change go.
    func settleKeptNames() {
        let map = keepNames
        guard !map.isEmpty else { return }
        let settle = { (list: inout [AlbumRecord]) in
            for i in list.indices { list[i].changes = list[i].changes.compactMap { ArtistNames.apply(map, to: $0) } }
        }
        settle(&review); settle(&kept)
        review.removeAll { $0.changes.isEmpty }
        kept.removeAll { $0.changes.isEmpty }
        save(review, "review.json")
        saveKept()
    }
}
