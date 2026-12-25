import Foundation
import SleeveCore
import SwiftUI

/// Everything that changes Music: write, merge, rejoin, delete, restore, and what an interrupted write left behind.
extension Engine {
    /// Writes whole albums, after saving a backup. Returns the number of tracks that kept the new values.
    @discardableResult
    func write(_ records: [AlbumRecord], auto: Bool = false) async -> Int {
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        for r in records { for c in r.changes { after[c.persistentID] = c.after; before[c.persistentID] = c.before } }
        guard !after.isEmpty, !writing else { return 0 }
        writing = true
        defer { writing = false }
        var labels: [String: AlbumRecord] = [:]
        for r in records { for c in r.changes { labels[c.persistentID] = r } }
        let ok = await apply(after: after, before: before, parts: records.map { $0.changes.map(\.persistentID) }, albums: records.map(\.key.album),
                             labels: labels, kind: .write, auto: auto)
        await rejoinSplit(Set(records.flatMap(\.memberIDs)).union(ok))
        let failed = Set(after.keys).subtracting(ok)
        log("write: \(ok.count) of \(after.count) songs in \(records.count) albums kept the new names")
        for pid in failed.prefix(20) {
            let now = tracksByID[pid].map { t in after[pid]!.keys.map { "\($0.rawValue)=\(t.value($0))" }.joined(separator: ", ") } ?? "not found"
            log("  \(pid) wanted \(after[pid]!.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: ", ")), Music has \(now)")
        }
        var notWritten = 0
        for r in records {
            let missed = r.changes.map(\.persistentID).filter(failed.contains)
            if let first = missed.first {
                if !review.contains(where: { $0.key == r.key }) { addToReview(r) }  // an auto-write that didn't stick
                let answers = missed.map { lastWrite[$0] }
                if answers.contains("stopped") { continue }  // you stopped it: nothing is wrong with the album
                // the song that failed says why, not the ones that were held back with it
                failures[r.key] = Self.reason(answers.first { $0 != "held" } ?? lastWrite[first])
                if answers.contains("changed") { seen.subtract(r.memberIDs) }  // the next Run looks at its names as they are now
                notWritten += 1
                continue
            }
            failures[r.key] = nil
            if let i = results.firstIndex(where: { $0.key == r.key }) { results[i].written = true }
            else { var w = r; w.written = true; results.append(w) }  // from an earlier run: keep it listed under Written
            review.removeAll { $0.key == r.key }
            kept.removeAll { $0.key == r.key }
        }
        save(seen, "seen.json")
        save(review, "review.json")
        saveKept()
        save(results, "results.json")
        syncFailures()
        if notWritten > 0 && error == nil { writeIssue = notWritten }
        // a song deleted from Music would hold its album back forever: drop it, so the rest can be written
        if lastWrite.values.contains("not found") { await pruneUnwritable() }
        return ok.count
    }

    /// Deletes one copy of songs that are in the library twice. Can't be undone from History.
    func deleteCopies(_ ids: [String]) async {
        guard !writing, !running else { return }
        writing = true
        defer { writing = false }
        do {
            let (gone, failed) = try await music.delete(ids)
            log("delete: \(gone.count) of \(ids.count) songs gone" + failed.map { "\n  \($0.key): \($0.value)" }.joined())
            if let reason = failed.values.first {
                error = plain(AttributedString(localized: "^[\(failed.count) song](inflect: true) couldn't be deleted. Music said: \(reason)"))
            }
            let prune = { (list: inout [AlbumRecord]) in
                for i in list.indices {
                    list[i].memberIDs.removeAll(where: gone.contains)
                    list[i].members?.removeAll { gone.contains($0.id) }
                    list[i].changes.removeAll { gone.contains($0.persistentID) }
                }
                list.removeAll { $0.memberIDs.isEmpty }
            }
            prune(&results); prune(&review); prune(&kept)
            pruneSplits(gone: gone)
            review.removeAll { $0.changes.isEmpty }
            gone.forEach { tracksByID[$0] = nil }
            save(results, "results.json"); save(review, "review.json"); saveKept()
        } catch {
            report(error)
        }
    }

    /// Give every album in a split group the names of `keep`, so Music shows one album again.
    func merge(_ group: [AlbumRecord], keep: AlbumRecord) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        do { try await reread(sources) } catch {
            report(error)
            return
        }
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        for r in group where r.key != keep.key {
            for pid in r.memberIDs {
                guard let t = tracksByID[pid] else { continue }
                after[pid] = [.album: keep.key.album, .albumArtist: keep.key.albumArtist]
                before[pid] = [.album: t.album, .albumArtist: t.albumArtist]
            }
        }
        guard !after.isEmpty else {
            error = String(localized: "Sleeve couldn't find these songs in Music. Run a check, then try again.")
            return
        }
        let parts = [group.flatMap(\.memberIDs).filter { after[$0] != nil }]  // one album: every copy gets its name, or none
        let ok = await apply(after: after, before: before, parts: parts, albums: group.map(\.key.album), labels: after.mapValues { _ in keep }, kind: .merge)
        log("merge into \(keep.key.album) / \(keep.key.albumArtist): \(ok.count) of \(after.count) songs")
        await rejoinSplit(Set(group.flatMap(\.memberIDs)))
        reportMissed(ok, of: after)
        // a copy leaves the list only once every one of its songs has the new name
        let merged = { (r: AlbumRecord) in r.key != keep.key && group.contains { $0.key == r.key } && r.memberIDs.allSatisfy(ok.contains) }
        results.removeAll(where: merged)
        review.removeAll(where: merged)  // split copies from earlier runs are listed from Review too
        pruneSplits(merged)
        save(results, "results.json")
        save(review, "review.json")
    }

    /// Reads the names Music shows now, for the library and these playlists.
    private func reread(_ playlists: [String]) async throws {
        for t in try await music.tracks(playlists) + music.tracks(nil) { tracksByID[t.persistentID] = t }
    }

    func reportMissed(_ ok: Set<String>, of after: [String: [Field: String]]) {
        guard ok.count < after.count, error == nil, !lastWrite.values.contains("stopped") else { return }
        error = plain(AttributedString(localized: "^[\(after.count - ok.count) song](inflect: true) didn't take the new name. Your backup is in History."))
    }

    /// Ends the write after the album it is on. What's written stays, and can be undone.
    func stopWriting() {
        guard let stopFile, !writeStopping else { return }
        writeStopping = true
        try? Data().write(to: stopFile)
    }

    /// Backup, write, read back. `parts` holds the song IDs album by album: outside a restore, an album gets all of
    /// its new names or keeps the old ones. Returns IDs whose values stuck.
    func apply(after: [String: [Field: String]], before: [String: [Field: String]], parts: [[String]], albums: [String],
                       labels: [String: AlbumRecord], kind: WriteProgress.Kind, auto: Bool = false, playlists: [String]? = nil) async -> Set<String> {
        let backup = Backup(file: Self.backupName(), date: Date(), playlists: playlists ?? writePlaces,
                            albums: albums, before: before, after: after, songAlbums: labels.mapValues(\.key.album), auto: auto ? true : nil,
                            kind: kind == .write ? nil : kind.rawValue, open: parts)
        let stop = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-\(UUID().uuidString).stop")
        stopFile = stop
        writeStopping = false
        defer { stopFile = nil; writeStopping = false; phase = String(localized: "Ready"); endProgress() }
        lastWrite = [:]  // so a failed write never shows the reasons of the one before
        undoable = nil
        lastChange = nil
        do {
            try keep(backup)  // before any write
        } catch {
            report(error)
            return []
        }
        var done = backup, ok: Set<String> = []
        do {
            phase = String(localized: "Writing \(after.count) tracks…")
            // the script reads each song back right after writing it: "ok" means Music shows the new names
            let res = try await music.write(Self.writes(parts, from: before, to: after, whole: kind != .restore), playlists: backup.playlists,
                                            stopFile: stop, progress: progressReporter(kind, total: after.count, labels: labels))
            lastWrite = res
            for (pid, r) in res where !r.hasPrefix("ok") { log("write \(pid): \(r)") }
            ok = Set(after.keys.filter { res[$0]?.hasPrefix("ok") == true })
            for pid in ok { for (f, v) in after[pid] ?? [:] { tracksByID[pid]?.set(f, v) } }
            done.open = nil
            done.failed = Dictionary(uniqueKeysWithValues: after.keys.filter { !ok.contains($0) }.map { ($0, Self.reason(res[$0])) })
            do { try keep(done) } catch { log("can't save how the write ended: \(error)") }
        } catch {
            report(error)
            // it may have stopped partway. A Music that doesn't answer or was closed is asked on the next run instead
            if case MusicBridge.BridgeError.noAnswer = error { return [] }
            guard music.isOpen, let settled = await settle(backup) else { return [] }
            done = settled
            ok = Set(after.keys.filter { settled.failed?[$0] == nil })
        }
        if kind != .restore && !ok.isEmpty { undoable = done; lastChange = done }
        return ok
    }

    private static func backupName() -> String { "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json" }

    static func writes(_ parts: [[String]], from: [String: [Field: String]], to: [String: [Field: String]], whole: Bool) -> [AlbumWrite] {
        let plain = { (v: [Field: String]) in Dictionary(uniqueKeysWithValues: v.map { ($0.key.rawValue, $0.value) }) }
        return parts.map { ids in
            AlbumWrite(songs: ids.compactMap { id in to[id].map { .init(id: id, expect: plain(from[id] ?? [:]), write: plain($0)) } }, whole: whole)
        }.filter { !$0.songs.isEmpty }
    }

    /// Writes that Sleeve didn't see the end of, because it was quit or Music stopped answering.
    func settleInterrupted() async {
        let open = history.filter { $0.open != nil }
        guard !open.isEmpty, !writing, music.isOpen else { return }
        writing = true
        defer { writing = false }
        for b in open { _ = await b.kind == "rejoin" ? putBack(b) : settle(b) != nil }
    }

    /// Looks at what an interrupted write left in Music, gives half-written albums their old names back and says in
    /// History what was written. Nil when Music couldn't be asked: the backup stays open for the next run.
    func settle(_ b: Backup) async -> Backup? {
        do {
            try await reread(b.playlists)
            let written = { (id: String) in b.after[id]?.allSatisfy { self.tracksByID[id]?.value($0.key) == $0.value } ?? false }
            var done = b, failed: [String: String] = [:], old: [String: [Field: String]] = [:]
            let why = String(localized: "The write was interrupted before this album was finished.")
            for ids in b.open ?? [] where !ids.allSatisfy(written) {
                for id in ids where !written(id) || b.kind != WriteProgress.Kind.restore.rawValue { failed[id] = why }
                guard b.kind != WriteProgress.Kind.restore.rawValue else { continue }
                for id in ids {  // only what the write changed: a name edited since stays
                    let undo = (b.before[id] ?? [:]).filter { b.after[id]?[$0.key] != $0.value && tracksByID[id]?.value($0.key) == b.after[id]?[$0.key] }
                    if !undo.isEmpty { old[id] = undo }
                }
            }
            if !old.isEmpty {
                let res = try await music.write(Self.writes([Array(old.keys)], from: b.after, to: old, whole: false), playlists: b.playlists,
                                                stopFile: FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-\(UUID().uuidString).stop")) { _, _ in }
                for (id, r) in res {
                    if r.hasPrefix("ok") { for (f, v) in old[id] ?? [:] { tracksByID[id]?.set(f, v) } } else { failed[id] = Self.reason("stuck") }
                }
            }
            done.open = nil
            done.failed = failed
            try keep(done)
            log("interrupted write \(b.file): \(b.after.count - failed.count) of \(b.after.count) songs written, \(old.count) put back")
            return done
        } catch {
            log("interrupted write \(b.file): can't check it now: \(error)")
            return nil
        }
    }

    /// Gives songs left under a rejoin's temporary album name their own back, and then forgets the backup.
    private func putBack(_ b: Backup) async -> Bool {
        do {
            let res = try await music.write(Self.writes(b.open ?? [], from: b.after, to: b.before, whole: false), playlists: [],
                                            stopFile: FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-\(UUID().uuidString).stop")) { _, _ in }
            // "changed": renamed by you since. "not found": deleted since.
            guard res.values.allSatisfy({ $0.hasPrefix("ok") || $0 == "changed" || $0 == "not found" }) else { return false }
            try FileManager.default.removeItem(at: historyDir.appendingPathComponent(b.file))
            history.removeAll { $0.file == b.file }
            return true
        } catch {
            log("rejoin \(b.file): can't put the names back now: \(error)")
            return false
        }
    }

    /// Puts back the names saved before a write: all of it, or only one album's songs.
    /// Saved in History like any write, so a restore can itself be undone.
    func restore(_ backup: Backup, album: HistoryAlbum? = nil) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        do {
            let only = album.map { Set($0.ids) }
            let before = only.map { ids in backup.before.filter { ids.contains($0.key) } } ?? backup.before
            // read again: a restore replaces whatever the songs are called now, and that is what undoing it brings back.
            // The restored albums are remembered by the names they get back, so every song of them is needed too
            try await reread(backup.playlists)
            var labels: [String: AlbumRecord] = [:]
            for r in albums { for pid in r.memberIDs where before[pid] != nil { labels[pid] = r } }
            var now: [String: [Field: String]] = [:]
            for (pid, names) in before {
                now[pid] = names.keys.reduce(into: [:]) { $0[$1] = tracksByID[pid]?.value($1) ?? backup.after[pid]?[$1] }
            }
            let back = await apply(after: before, before: now, parts: historyAlbums(backup).map { $0.ids.filter { before[$0] != nil } },
                                   albums: album.map { [$0.album] } ?? backup.albums, labels: labels, kind: .restore, playlists: backup.playlists)
            log("restore \(backup.file): \(back.count) of \(before.count) songs")
            let bad = before.count - back.count
            await rejoinSplit(back)
            rememberRestored(backup, ids: back)
            if bad > 0 && error == nil && !lastWrite.values.contains("stopped") { error = String(localized: "\(bad) tracks could not be restored") }
            let restoredAlbums = album.map { Set([$0.album]) } ?? Set(backup.albums)
            for i in results.indices where restoredAlbums.contains(results[i].key.album) { results[i].written = false }
            save(results, "results.json")  // or the albums show as Written again after a relaunch
        } catch {
            report(error)
        }
    }

    /// What the Review page lists: the last run, plus albums from earlier runs still waiting in Review.
    var albums: [AlbumRecord] {
        var listed = Set(results.map(\.key))
        let waiting = review.filter { listed.insert($0.key).inserted }
        return results + waiting + kept.filter { listed.insert($0.key).inserted }
    }

    /// Songs with the same names that Music files as two albums: rename the album for a moment and back.
    func rejoin(_ group: [AlbumRecord]) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        let ids = group.flatMap(\.memberIDs)
        let names = Dictionary(group.flatMap { r in r.memberIDs.map { ($0, tracksByID[$0]?.album ?? r.key.album) } }, uniquingKeysWith: { a, _ in a })
        // kept until every song has its own name again: Sleeve or Music may be quit in between
        let backup = Backup(file: Self.backupName(), date: Date(), playlists: [], albums: [group[0].key.album],
                            before: names.mapValues { [.album: $0] }, after: names.mapValues { [.album: $0 + MusicBridge.rejoinSuffix] },
                            songAlbums: names, kind: "rejoin", open: [ids])
        do {
            try keep(backup)
            var left: Set<String> = Set(ids), problem: Error?
            do { left = try await music.rejoin(ids) } catch { problem = error }
            log("rejoin \(group[0].key.album) / \(group[0].key.albumArtist): \(ids.count - left.count) of \(ids.count) songs")
            guard await putBack(backup) else {
                error = plain(AttributedString(localized: "^[\(left.count) song](inflect: true) may still have a temporary album name ending in “(Sleeve)”. Sleeve puts the names back on the next run."))
                return
            }
            if let problem { throw problem }
            try await Task.sleep(for: .seconds(2))  // Music saves its library a moment after a change
            let filed = try await music.albumIDs()
            guard Set(ids.compactMap { filed[$0] }).count <= 1 else {
                error = String(localized: "Music still files these songs as separate albums. Try again in a minute.")
                return
            }
            splits.removeAll { $0.first?.key == group[0].key && Set($0.map(\.key)).count == 1 }
            save(splits, "splits.json")
        } catch {
            report(error)
        }
    }

    /// After a write: written albums that Music now files as more than one album are listed on Split albums, to
    /// rejoin from there. Not rejoined here: renaming many albums back and forth right after a write left Music
    /// showing them without artist or cover until it was restarted.
    func rejoinSplit(_ ids: Set<String>) async {
        try? await Task.sleep(for: .seconds(2))  // Music saves its library a moment after a write
        guard let filed = try? await music.albumIDs(), !filed.isEmpty else { return }
        let keys = Set(ids.compactMap { tracksByID[$0]?.albumKey })
        let raw = Planner.splitAlbums(tracksByID.values.filter { keys.contains($0.albumKey) }, known: albums, filedAs: filed)
            .filter { Set($0.map(\.key)).count == 1 && !isApart($0) }
        guard !raw.isEmpty else { return }
        let foundKeys = Set(raw.map { $0[0].key })
        let found = await withCovers(raw)
        splits = (splits.filter { !$0.contains { foundKeys.contains($0.key) } } + found).sorted { $0[0].key.album < $1[0].key.album }
        save(splits, "splits.json")
        log("after write: \(found.count) albums filed twice by Music, listed on Split albums")
    }

    /// Groups no run has seen get their cover from the catalog: one search for the album's first song.
    private func withCovers(_ groups: [[AlbumRecord]]) async -> [[AlbumRecord]] {
        var out = groups
        for (i, group) in groups.enumerated() where !group.contains(where: { $0.artwork != nil }) {
            guard let seed = group.lazy.flatMap(\.memberIDs).compactMap({ self.tracksByID[$0] }).first else { continue }
            for store in Store.lookupCandidates.prefix(2) {
                guard let found = try? await catalog.searchSong("\(seed.name) \(seed.artist)", store: store),
                      let art = Matcher.findCollection(seed, in: found)?.artworkUrl100 else { continue }
                for j in out[i].indices { out[i][j].artwork = art }
                break
            }
        }
        return out
    }

    /// Reads the whole library and lists the albums Music shows more than once. Runs lend what they know:
    /// albums a run found to be one catalog album are listed too, with their artwork.
    func findSplits() async {
        guard !busy else { return }
        checkingSplits = true
        defer { checkingSplits = false }
        do {
            let tracks = try await music.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            var filed: [String: String] = [:]
            do { filed = try await music.albumIDs() } catch { log("split check: can't read Music's albums: \(error)") }
            let known = albums, files = filed
            let found = await Task.detached { Planner.splitAlbums(tracks, known: known, filedAs: files) }.value
            splits = await withCovers(found.filter { !isApart($0) })
            splitsChecked = Date()
            defaults.set(splitsChecked, forKey: Pref.splitsChecked)
            save(splits, "splits.json")
            log("split check: \(splits.count) split albums among \(tracks.count) songs")
        } catch {
            report(error)
        }
    }
}
