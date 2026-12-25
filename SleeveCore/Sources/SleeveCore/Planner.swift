import Foundation

/// Where the new names come from.
public enum NameSource: String, Codable, Sendable {
    case taiwan  // the Taiwan store for every song; the Japan store only for albums Taiwan doesn't sell
    case own     // each song's own store: Japan for Japanese songs, Taiwan for Taiwanese songs
    // English songs always take the US store's names.
}

/// Resolves albums against the catalog. Music.app access stays outside, so this is testable.
public struct Planner: Sendable {
    public var catalog: Catalog
    /// Stores to find songs in by the names Music shows now, tried in order. The store that finds a song moves
    /// to the front, so a library that matches one store (usually) pays for one search per album.
    public var lookupStores: [String]
    public var regions: Set<Region>
    public var names: NameSource
    /// Artist names you chose to keep (other name -> kept name): new names never bring the other ones back.
    public var keepNames: [String: String] = [:]
    /// Lookups in a row the store didn't answer.
    var strikes = 0

    public init(catalog: Catalog, lookupStores: [String] = ["gb"], regions: Set<Region> = [.jp, .tw, .en], names: NameSource = .own) {
        self.catalog = catalog; self.lookupStores = lookupStores; self.regions = regions; self.names = names
    }

    /// Albums to check, in playlist order. Library copies are folded into each group so album fields
    /// are written to every copy (or none) and Music never splits the album.
    public static func groups(sourceTracks: [LocalTrack], libraryTracks: [LocalTrack],
                              only: Set<String>? = nil) -> [Group] {
        var byAlbum: [AlbumKey: [String: LocalTrack]] = [:]
        for t in libraryTracks + sourceTracks { byAlbum[t.albumKey, default: [:]][t.persistentID] = t }
        var seen = Set<AlbumKey>(), out: [(AlbumKey, LocalTrack, [LocalTrack])] = []
        for t in sourceTracks where !t.album.isEmpty && !seen.contains(t.albumKey) {
            if let only, !only.contains(t.persistentID) { continue }
            seen.insert(t.albumKey)
            let members = (byAlbum[t.albumKey] ?? [:]).values.sorted { ($0.discNumber, $0.trackNumber) < ($1.discNumber, $1.trackNumber) }
            out.append((t.albumKey, t, members))
        }
        return out
    }

    public typealias Group = (key: AlbumKey, seed: LocalTrack, members: [LocalTrack])

    /// Local names that are already in a CJK script everywhere: nothing to restore.
    public static func alreadyOriginal(_ t: LocalTrack) -> Bool {
        Matcher.isCJK(t.name) && Matcher.isCJK(t.album) && Matcher.isCJK(t.artist)
    }

    /// One failed lookup costs its album, not the run. Without a connection, or after three in a row without an
    /// answer, the rest would fail too: then it ends the run.
    mutating func tolerate(_ error: Error) throws {
        if error is Catalog.LookupError { return }
        guard let e = error as? URLError, ![.notConnectedToInternet, .networkConnectionLost, .cancelled].contains(e.code) else { throw error }
        strikes += 1
        if strikes >= 3 { throw error }
    }

    /// These albums in one store, and the ones it couldn't look up.
    mutating func rows(_ ids: [Int], store: String, failed: inout Set<Int>) async throws -> [Int: [CatalogTrack]] {
        guard !ids.isEmpty else { return [:] }
        do {
            let out = try await catalog.albumTracks(ids, store: store)
            strikes = 0
            failed.formUnion(Set(ids).subtracting(out.keys))
            return out
        } catch {
            try tolerate(error)
            failed.formUnion(ids)
            return [:]
        }
    }

    /// Resolve a batch of albums: one search per album, then the album lookups for the whole batch
    /// in a few requests (3 requests per 10 albums instead of 30). `searching` reports progress.
    /// Albums the catalog couldn't answer for come back as lookupFailed.
    public mutating func resolve(_ batch: [Group], searching: @Sendable (AlbumKey, String?) async -> Void = { _, _ in }) async throws -> [AlbumRecord] {
        var recs: [AlbumRecord] = [], hits: [Int: (track: CatalogTrack, store: String)] = [:]
        for (i, g) in batch.enumerated() {
            try Task.checkCancellation()
            await searching(g.key, nil)
            var rec = AlbumRecord(key: g.key, displayArtist: g.key.albumArtist.isEmpty ? g.seed.artist : g.key.albumArtist, status: .notFound)
            rec.memberIDs = g.members.map(\.persistentID)
            rec.members = g.members.map { Member(id: $0.persistentID, disc: $0.discNumber, track: $0.trackNumber, cloud: $0.cloud, title: $0.name) }
            let term = "\(g.seed.name) \(g.seed.artist)"
            do {
                if Self.alreadyOriginal(g.seed) {
                    // one search in the matching store, only to learn the catalog album for split detection
                    let store = Matcher.has(g.seed.name + g.seed.album + g.seed.artist, Matcher.kana) ? "jp" : "tw"
                    if let h = Matcher.findCollection(g.seed, in: try await catalog.searchSong(term, store: store)) {
                        rec.collectionId = h.collectionId
                        rec.artwork = h.artworkUrl100
                        await searching(g.key, h.artworkUrl100)
                    }
                    rec.status = .noChange
                } else if let (hit, store) = try await find(g.seed, term: term), let cid = hit.collectionId {
                    rec.collectionId = cid
                    rec.artwork = hit.artworkUrl100
                    hits[i] = (hit, store)
                    await searching(g.key, hit.artworkUrl100)
                }
                strikes = 0
            } catch {
                try tolerate(error)
                rec.status = .lookupFailed
            }
            recs.append(rec)
        }
        let ids = hits.values.compactMap(\.track.collectionId)
        guard !ids.isEmpty else { return recs }
        var failed = Set<Int>()
        var source: [Int: [CatalogTrack]] = [:]  // each album as listed in the store that found it
        for (store, found) in Dictionary(grouping: hits.values, by: \.store) {
            source.merge(try await rows(found.compactMap(\.track.collectionId), store: store, failed: &failed)) { a, _ in a }
        }
        // only the stores each album needs: a genre that settles the region leaves just the store the names come
        // from, a region turned off leaves none, so a batch of such albums skips whole requests
        let byGenre = hits.values.reduce(into: [Int: Region]()) { out, h in
            out[h.track.collectionId!] = Matcher.region(genre: h.track.primaryGenreName ?? "")
        }
        func needing(_ keep: (Region?) -> Bool) -> [Int] { ids.filter { keep(byGenre[$0]) } }
        let regions = regions, names = names
        let off = { (r: Region?) in r.map { !regions.contains($0) } ?? false }
        let twAll = try await rows(needing { !off($0) && ($0 != .jp || names == .taiwan) }, store: "tw", failed: &failed)
        let jpAll = try await rows(needing { r in !off(r) && r != .tw && (r != .jp || names == .own) }
                                   + needing { $0 == .jp && !off($0) && names == .taiwan }.filter { twAll[$0]?.isEmpty ?? true },
                                   store: "jp", failed: &failed)
        let usAll = regions.contains(.en) ? try await rows(needing { $0 == nil }, store: "us", failed: &failed) : [:]
        for (i, (hit, _)) in hits {
            let g = batch[i], cid = hit.collectionId!
            // an empty answer would read as "not sold here" and decide the language wrongly
            if failed.contains(cid) { recs[i].status = .lookupFailed; continue }
            let src = source[cid] ?? [], jp = jpAll[cid] ?? [], tw = twAll[cid] ?? [], us = usAll[cid] ?? []
            let matched = Matcher.matchMembers(g.members, source: src)
            guard let (region, evidence) = Matcher.pickRegion(genre: hit.primaryGenreName ?? g.seed.genre, jp: jp, tw: tw, us: us) else {
                recs[i].status = .notJPTW
                continue
            }
            recs[i].region = region
            recs[i].evidence = evidence
            guard regions.contains(region) else { recs[i].status = .disabledRegion; continue }
            let target = switch (region, names) {
            case (.en, _): us
            case (_, .own): region == .jp ? jp : tw
            case (_, .taiwan): tw.isEmpty && region == .jp ? jp : tw  // a Japanese album Taiwan doesn't sell keeps the Japan store's names
            }
            guard !target.isEmpty else { recs[i].status = .notInStore; continue }  // no names to take: not "already fine"
            let writes = Matcher.planAlbum(members: g.members, matched: matched, source: src, target: target, latin: region == .en)
            let byID = Dictionary(g.members.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            recs[i].changes = writes.keys.sorted().compactMap { pid in
                guard let t = byID[pid], let after = writes[pid] else { return nil }
                return ArtistNames.apply(keepNames, to: TrackChange(persistentID: pid, before: after.keys.reduce(into: [:]) { $0[$1] = t.value($1) },
                                                                    after: after, title: t.name))
            }
            recs[i].status = !Matcher.complete(g.members, matched, target) ? .partial : (recs[i].changes.isEmpty ? .noChange : .change)
        }
        return recs
    }

    /// The catalog song for this local track, from the first store that lists it under the same names.
    mutating func find(_ seed: LocalTrack, term: String) async throws -> (CatalogTrack, String)? {
        for (n, store) in lookupStores.enumerated() {
            if let hit = Matcher.findCollection(seed, in: try await catalog.searchSong(term, store: store)) {
                if n > 0 { lookupStores.remove(at: n); lookupStores.insert(store, at: 0) }
                return (hit, store)
            }
        }
        // not in the search API yet: Apple Music's web search, then the albums it lists, by song, album and length
        // (not artist: the artists may carry names you kept)
        for store in lookupStores.prefix(1) {
            let ids = await catalog.webAlbums(seed.name, store: store)
            guard !ids.isEmpty else { continue }
            // album IDs are the same in every store, but the library may show another store's names than the one searched
            for names in lookupStores {
                let rows = try await catalog.albumTracks(ids, store: names)
                if let hit = ids.lazy.compactMap({ rows[$0] }).joined().first(where: { r in
                    Matcher.norm(r.trackName) == Matcher.norm(seed.name) && Matcher.norm(r.collectionName) == Matcher.norm(seed.album)
                        && Matcher.closeDuration(seed.duration, r.trackTimeMillis)
                }) { return (hit, names) }
            }
        }
        return nil
    }

    /// Songs that are in the library twice, once as your own file and once from Apple Music, spread over the
    /// albums of one split group. Music shows the two copies as two albums when their album artists differ.
    /// Only songs with a twin of the same name on the same disc and track: a song in one copy only stays out, and
    /// so does a different song at that number (an edition with a bonus track in the middle), or a song whose name
    /// Sleeve doesn't know.
    public static func duplicates(_ group: [AlbumRecord]) -> (own: [String], appleMusic: [String])? {
        let members = group.flatMap { $0.members ?? [] }.filter { $0.cloud != nil && $0.track > 0 }
        let twins = { (a: Member, b: Member) in a.title.map(loose).map { !$0.isEmpty && $0 == b.title.map(loose) } ?? false }
        var own: [String] = [], appleMusic: [String] = []
        for (_, same) in Dictionary(grouping: members, by: { [$0.disc, $0.track] }) {
            let am = same.filter(\.isAppleMusic), mine = same.filter { !$0.isAppleMusic }
            own += mine.filter { m in am.contains { twins($0, m) } }.map(\.id)
            appleMusic += am.filter { a in mine.contains { twins(a, $0) } }.map(\.id)
        }
        return own.isEmpty ? nil : (own.sorted(), appleMusic.sorted())
    }

    /// Albums Music shows more than once: the same album under names that differ only in spacing, case,
    /// punctuation or full-width characters, or that a run found to be one catalog album. Name-alike albums
    /// also need the same album artist, shared songs (same name, or same disc and track number at the same length) or
    /// songs that fill each other's track numbers, so two different "Greatest Hits" stay apart, and so do two albums
    /// a run matched to different releases. `known` lends artwork and collection IDs from runs. Groups, each sorted by name.
    /// `filedAs` (song ID -> Music's own album ID) finds the other kind: songs with the same names that Music still
    /// files as two albums, listed as one record per Music album under the same names.
    public static func splitAlbums(_ tracks: [LocalTrack], known: [AlbumRecord] = [], filedAs: [String: String] = [:]) -> [[AlbumRecord]] {
        let albums = Dictionary(grouping: tracks.filter { !$0.album.isEmpty }, by: \.albumKey)
        let info = Dictionary(known.map { ($0.key, $0) }, uniquingKeysWith: { a, b in a.collectionId != nil ? a : b })
        let keys = albums.keys.sorted { ($0.album, $0.albumArtist) < ($1.album, $1.albumArtist) }
        var root = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })
        func find(_ k: AlbumKey) -> AlbumKey { var k = k; while root[k]! != k { k = root[k]! }; return k }
        func join(_ a: AlbumKey, _ b: AlbumKey) { root[find(b)] = find(a) }

        for (_, same) in Dictionary(grouping: keys, by: { loose($0.album) }) where same.count > 1 {
            for (i, a) in same.enumerated() { for b in same[(i + 1)...] where find(a) != find(b) {
                if let x = info[a]?.collectionId, let y = info[b]?.collectionId, x != y { continue }  // a run found two releases
                if loose(a.albumArtist) == loose(b.albumArtist) || sharesSongs(albums[a]!, albums[b]!)
                    || fillsHoles(albums[a]!, albums[b]!) { join(a, b) }
            } }
        }
        let byCatalog = Dictionary(grouping: keys.filter { info[$0]?.collectionId != nil }, by: { info[$0]!.collectionId! })
        for (_, same) in byCatalog { for k in same.dropFirst() { join(same[0], k) } }

        let named = Dictionary(grouping: keys, by: find).values.filter { $0.count > 1 }
        let inNamed = Set(named.joined())
        let filed: [[AlbumRecord]] = keys.filter { !inNamed.contains($0) }.compactMap { k in
            let parts = Dictionary(grouping: albums[k]!.filter { filedAs[$0.persistentID] != nil }) { filedAs[$0.persistentID]! }
            guard parts.count > 1 else { return nil }
            return parts.values.map { record(k, $0.sorted { ($0.discNumber, $0.trackNumber) < ($1.discNumber, $1.trackNumber) }, info[k]) }
                .sorted { ($0.members?.first?.disc ?? 0, $0.members?.first?.track ?? 0) < ($1.members?.first?.disc ?? 0, $1.members?.first?.track ?? 0) }
        }
        return (named.map { $0.map { k in record(k, albums[k]!, info[k]) } } + filed)
            .sorted { $0[0].key.album < $1[0].key.album }
    }

    /// A name for comparing: full-width folded, lowercased, letters and digits only.
    static func loose(_ s: String) -> String {
        String(String.UnicodeScalarView(s.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)))
    }

    /// At least two songs (one, for a single) of the smaller album have a twin in the other.
    static func sharesSongs(_ a: [LocalTrack], _ b: [LocalTrack]) -> Bool {
        let (small, big) = a.count <= b.count ? (a, b) : (b, a)
        let names = Set(big.map { loose($0.name) }.filter { !$0.isEmpty })
        let twins = small.filter { t in
            names.contains(loose(t.name)) || big.contains { $0.trackNumber > 0 && $0.trackNumber == t.trackNumber
                && $0.discNumber == t.discNumber && abs($0.duration - t.duration) <= 2 }
        }
        return twins.count >= min(2, small.count)
    }

    /// The smaller album's songs all take numbers the bigger one is missing below its last song: one album whose
    /// songs got different album artists (GorDoN 1–3, 5, 6 and 國蛋 4).
    static func fillsHoles(_ a: [LocalTrack], _ b: [LocalTrack]) -> Bool {
        let (small, big) = a.count <= b.count ? (a, b) : (b, a)
        guard big.count >= 2 else { return false }
        let taken = Set(big.map { [$0.discNumber, $0.trackNumber] })
        let last = Dictionary(big.map { ($0.discNumber, $0.trackNumber) }, uniquingKeysWith: max)
        return small.allSatisfy { t in t.trackNumber > 0 && !taken.contains([t.discNumber, t.trackNumber])
            && t.trackNumber < last[t.discNumber, default: 0] }
    }

    static func record(_ key: AlbumKey, _ tracks: [LocalTrack], _ known: AlbumRecord?) -> AlbumRecord {
        var r = AlbumRecord(key: key, displayArtist: key.albumArtist.isEmpty ? tracks[0].artist : key.albumArtist,
                            status: .noChange, collectionId: known?.collectionId)
        r.artwork = known?.artwork
        r.memberIDs = tracks.map(\.persistentID)
        r.members = tracks.map { Member(id: $0.persistentID, disc: $0.discNumber, track: $0.trackNumber, cloud: $0.cloud, title: $0.name) }
        return r
    }
}
