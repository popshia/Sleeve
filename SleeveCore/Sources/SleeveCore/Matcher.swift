import Foundation

/// Pure matching and decision logic. No I/O, fully unit-tested.
public enum Matcher {
    public static let durationTolerance = 3.0
    static let jpGenres = ["j-pop", "j-rock", "anime", "enka", "kayokyoku", "japanese", "j-hip-hop", "vocaloid"]
    static let zhGenres = ["mandopop", "cantopop", "c-pop", "taiwanese", "chinese", "hokkien"]
    /// Asian-language genres that are neither Japanese nor Taiwanese: never treated as English.
    static let otherAsianGenres = ["k-pop", "korean", "thai", "t-pop", "indonesian", "malaysian", "filipino", "opm", "vietnamese"]

    // MARK: script tests

    public static func has(_ s: String, _ ranges: [ClosedRange<UInt32>]) -> Bool {
        s.unicodeScalars.contains { c in ranges.contains { $0.contains(c.value) } }
    }
    public static let kana: [ClosedRange<UInt32>] = [0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F]
    static let hiraganaOrHan: [ClosedRange<UInt32>] = [0x3040...0x309F, 0x3400...0x4DBF, 0x4E00...0x9FFF]
    static let cjk: [ClosedRange<UInt32>] = [0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xAC00...0xD7AF]
    public static func isCJK(_ s: String) -> Bool { has(s, cjk) }

    // MARK: matching

    public static func norm(_ s: String?) -> String {
        (s ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    static func closeDuration(_ local: Double, _ millis: Double?) -> Bool {
        guard let millis else { return false }
        return abs(local - millis / 1000) <= durationTolerance
    }

    /// The catalog song that is exactly this local track: title, artist, album and length all agree.
    public static func findCollection(_ t: LocalTrack, in results: [CatalogTrack]) -> CatalogTrack? {
        results.first {
            norm($0.trackName) == norm(t.name) && norm($0.artistName) == norm(t.artist)
                && norm($0.collectionName) == norm(t.album) && closeDuration(t.duration, $0.trackTimeMillis)
        }
    }

    /// persistentID -> catalog trackId, by disc/track number (title as fallback) and length.
    public static func matchMembers(_ members: [LocalTrack], source: [CatalogTrack]) -> [String: Int] {
        var byPos: [String: CatalogTrack] = [:]
        for r in source { byPos["\(r.discNumber ?? 1)-\(r.trackNumber ?? 0)"] = r }
        var matched: [String: Int] = [:]
        for t in members {
            var r = byPos["\(max(t.discNumber, 1))-\(t.trackNumber)"]
            if r == nil || norm(r?.trackName) != norm(t.name) {
                r = source.first { norm($0.trackName) == norm(t.name) }
            }
            if let r, let id = r.trackId, closeDuration(t.duration, r.trackTimeMillis) { matched[t.persistentID] = id }
        }
        return matched
    }

    // MARK: region

    /// The region a genre name alone settles: Japanese or Taiwanese, or nil.
    public static func region(genre: String) -> Region? {
        let g = norm(genre)
        if jpGenres.contains(where: g.contains) { return .jp }
        if zhGenres.contains(where: g.contains) { return .tw }
        return nil
    }

    /// Apple's catalog has no "original language" field. Each store shows its own language and romanizes
    /// the other's, so comparing the same catalog tracks in the JP and TW stores reveals the origin.
    /// `us` (the US store, English genre names) spots English songs the Taiwan store gives Chinese names.
    public static func pickRegion(genre: String, jp: [CatalogTrack], tw: [CatalogTrack], us: [CatalogTrack] = []) -> (Region, Evidence)? {
        for g in [genre, us.first?.primaryGenreName ?? ""] {  // the found song's genre first, then the US store's
            if let r = region(genre: g) { return (r, .genre) }
        }
        let g = norm(genre) + " " + norm(us.first?.primaryGenreName)
        if isEnglish(genre: g, jp: jp, tw: tw, us: us) { return (.en, .genre) }
        // artist names are not evidence: stores often show Han names for Latin-named artists
        let fields: [Field] = [.name, .album]
        if jp.isEmpty || tw.isEmpty {  // sold in only one store: that store's native script decides
            let rows = jp.isEmpty ? tw : jp
            let native = jp.isEmpty ? cjk : hiraganaOrHan
            let found = rows.contains { r in fields.contains { has(r.text($0) ?? "", native) } }
            return found ? (jp.isEmpty ? .tw : .jp, .singleStore) : nil
        }
        let twById = Dictionary(tw.compactMap { r in r.trackId.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        var jpOnly = 0, twOnly = 0, same = 0, differ = 0, sameKana = false
        for j in jp {
            guard let id = j.trackId, let w = twById[id] else { continue }
            for f in fields {
                let a = j.text(f) ?? "", b = w.text(f) ?? ""
                let ja = has(a, cjk), tb = has(b, cjk)
                if ja && !tb {
                    if has(a, hiraganaOrHan) { jpOnly += 1 }  // katakana-only = transliterated Western title
                } else if tb && !ja {
                    twOnly += 1
                } else if ja && tb {
                    if a == b { same += 1; sameKana = sameKana || has(a, kana) } else { differ += 1 }
                }
            }
        }
        if jpOnly > 0 && twOnly == 0 { return (.jp, .scriptDiff) }
        if twOnly > 0 && jpOnly == 0 { return (.tw, .scriptDiff) }
        if same > 0 && jpOnly + twOnly + differ == 0 { return (sameKana ? .jp : .tw, .sameHan) }  // both stores agree; kana means Japanese
        return nil
    }

    /// A Western album: a non-Asian US genre, Latin names in the US store, no Japanese script in the Japan store's
    /// titles, and Latin song titles in the Taiwan store (which may still translate the album or artist).
    /// The US store translates Taiwanese titles into English, so the Japan and Taiwan stores keep that apart.
    static func isEnglish(genre g: String, jp: [CatalogTrack], tw: [CatalogTrack], us: [CatalogTrack]) -> Bool {
        guard !us.isEmpty, us.first?.primaryGenreName != nil, !otherAsianGenres.contains(where: g.contains) else { return false }
        let fields: [Field] = [.name, .album]
        return !us.contains { r in (fields + [.artist]).contains { isCJK(r.text($0) ?? "") } }
            && !jp.contains { r in fields.contains { has(r.text($0) ?? "", hiraganaOrHan) } }
            && !tw.contains { isCJK($0.trackName ?? "") }
    }

    // MARK: plan

    /// Target value only when it is non-Latin and different; official Latin names stay.
    /// With `latin` (English songs) the other way round: a Latin target replaces a name in Chinese or Japanese.
    static func localized(_ current: String, _ target: String?, latin: Bool = false) -> String? {
        guard let target, !target.isEmpty, target != current else { return nil }
        if latin { return isCJK(current) && !isCJK(target) ? target : nil }
        return isCJK(target) ? target : nil
    }

    /// persistentID -> new values for one album. Album fields go to every copy or to none.
    public static func planAlbum(members: [LocalTrack], matched: [String: Int], source: [CatalogTrack],
                                 target: [CatalogTrack], latin: Bool = false) -> [String: [Field: String]] {
        let tgt = Dictionary(target.compactMap { r in r.trackId.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let src = Dictionary(source.compactMap { r in r.trackId.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        var writes: [String: [Field: String]] = [:]
        for t in members {
            guard let id = matched[t.persistentID], let r = tgt[id] else { continue }
            if let v = localized(t.name, r.trackName, latin: latin) { writes[t.persistentID, default: [:]][.name] = v }
            if let v = localized(t.artist, r.artistName, latin: latin) { writes[t.persistentID, default: [:]][.artist] = v }
        }
        guard complete(members, matched, target), let first = members.first else { return writes }
        let album = localized(first.album, mostCommon(target.compactMap(\.collectionName)), latin: latin)
        // album artist: translate through a track whose source artist equals the local album artist
        let aaSource = first.albumArtist.isEmpty ? first.artist : first.albumArtist
        let same = src.compactMap { id, s in norm(s.artistName) == norm(aaSource) ? tgt[id]?.artistName : nil }
        let albumArtist = localized(aaSource, mostCommon(same), latin: latin)
        for t in members {
            if let album { writes[t.persistentID, default: [:]][.album] = album }
            if let albumArtist, !t.albumArtist.isEmpty { writes[t.persistentID, default: [:]][.albumArtist] = albumArtist }
        }
        return writes
    }

    /// Every song was matched and is sold in the store the names come from. Otherwise the album is Partial.
    static func complete(_ members: [LocalTrack], _ matched: [String: Int], _ target: [CatalogTrack]) -> Bool {
        let sold = Set(target.compactMap(\.trackId))
        return !sold.isEmpty && members.allSatisfy { matched[$0.persistentID].map(sold.contains) ?? false }
    }

    static func mostCommon(_ xs: [String]) -> String? {
        var counts: [String: Int] = [:]
        for x in xs { counts[x, default: 0] += 1 }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }
}
