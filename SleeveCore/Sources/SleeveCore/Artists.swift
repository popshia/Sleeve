import Foundation

/// One artist's name you chose to keep, and the names it replaces (the same artist in other languages).
public struct ArtistChoice: Codable, Hashable, Sendable {
    public var keep: String
    public var others: [String]

    public init(keep: String, others: [String]) { self.keep = keep; self.others = others }
}

/// Where a name comes from: the Apple Music stores that credit it, and the artist's catalog ID when one store
/// credits the name alone.
public struct ArtistSource: Codable, Hashable, Sendable {
    public var stores: [String]
    public var artistId: Int?

    public init(stores: [String], artistId: Int? = nil) { self.stores = stores; self.artistId = artistId }
}

/// The names of one artist found in the library or the catalog, with how many songs use each now.
public struct ArtistGroup: Codable, Hashable, Sendable {
    public var names: [String]
    public var songs: [String: Int]
    /// Names the catalog or a run's store gave; a name only in your library has none. Missing before 3.2.
    public var sources: [String: ArtistSource]? = nil

    public init(names: [String], songs: [String: Int]) { self.names = names; self.songs = songs }

    /// Names that songs in the library use now.
    public var inUse: [String] { names.filter { (songs[$0] ?? 0) > 0 } }
}

public enum ArtistNames {
    /// Other name -> the name to keep.
    public static func map(_ choices: [ArtistChoice]) -> [String: String] {
        var out: [String: String] = [:]
        for c in choices { for o in c.others where o != c.keep { out[o] = c.keep } }
        return out
    }

    /// `s` with every other name replaced by the name to keep, only where it stands as a whole name: next to a
    /// space, punctuation or the ends ("GorDoN & 蛋堡", "(feat. 蛋堡)"), never inside a longer word.
    public static func rename(_ s: String, _ map: [String: String]) -> String {
        guard !map.isEmpty, !s.isEmpty else { return s }
        // One pass, longest name first, kept names included: "Asiaboy" inside a kept "Asiaboy 禁藥王" stays, and
        // what was put in is never renamed again.
        let names = Set(map.keys).union(map.values).sorted { $0.count > $1.count }
        var out = "", i = s.startIndex
        scan: while i < s.endIndex {
            if i == s.startIndex || !isWordChar(s[s.index(before: i)]) {
                for n in names where s[i...].hasPrefix(n) {
                    let end = s.index(i, offsetBy: n.count)
                    if end == s.endIndex || !isWordChar(s[end]) { out += map[n] ?? n; i = end; continue scan }
                }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// `rename` for one field: artist fields are credits, so every name in them; song and album names only inside a
    /// featuring part ("Song (feat. 國蛋)"), so a song or album that merely contains the name ("GET LUCKY") stays.
    public static func rename(_ s: String, field: Field, _ map: [String: String]) -> String {
        if field == .artist || field == .albumArtist { return rename(s, map) }
        var out = "", i = s.startIndex
        for m in s.matches(of: #/[(\[](?i:feat\.|ft\.|featuring|with)\s[^)\]]*[)\]]/#) {
            out += s[i..<m.range.lowerBound] + rename(String(s[m.range]), map)
            i = m.range.upperBound
        }
        return out + s[i...]
    }

    /// The single artists in a credit: "國蛋 & 蛋堡", "A, B & C", "A feat. B".
    public static func split(_ credit: String) -> [String] {
        credit.split(separator: #/\s*(?:&|,|、|＆)\s*|\s+(?:x|X|feat\.|ft\.|with)\s+/#)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Two credits for the same song (two stores, or before and after a write) paired artist by artist.
    public static func pairs(_ a: String, _ b: String) -> [(String, String)] {
        let x = split(a), y = split(b)
        guard x.count == y.count else { return [] }
        return zip(x, y).filter { $0 != $1 }
    }

    /// How many songs credit each artist. A library repeats its credits, so each one is taken apart once.
    public static func songCounts(_ library: [LocalTrack]) -> [String: Int] {
        var parts: [String: [String]] = [:], out: [String: Int] = [:]
        func names(_ credit: String) -> [String] {
            if let known = parts[credit] { return known }
            let n = split(credit)
            parts[credit] = n
            return n
        }
        for t in library { for n in Set(names(t.artist) + names(t.albumArtist)) { out[n, default: 0] += 1 } }
        return out
    }

    /// Every song of the library that `map` renames, with its names before and after.
    public static func renames(in library: [LocalTrack], _ map: [String: String]) -> (before: [String: [Field: String]], after: [String: [Field: String]]) {
        var before: [String: [Field: String]] = [:], after: [String: [Field: String]] = [:], known: [Field: [String: String]] = [:]
        for t in library {
            for f in Field.allCases {
                let v = t.value(f)
                guard map.keys.contains(where: v.contains) else { continue }
                let n = known[f]?[v] ?? rename(v, field: f, map)
                known[f, default: [:]][v] = n
                if n != v { after[t.persistentID, default: [:]][f] = n; before[t.persistentID, default: [:]][f] = v }
            }
        }
        return (before, after)
    }

    /// Names joined by `pairs`, and names in the library that differ only in case or width (VAUNDY, Vaundy),
    /// counted in the library's songs. Only artists with at least one song.
    public static func groups(pairs: [(String, String)], library: [LocalTrack]) -> [ArtistGroup] {
        let songs = songCounts(library)
        var root: [String: String] = [:]
        func find(_ n: String) -> String { var n = n; while let r = root[n], r != n { n = r }; return n }
        func join(_ a: String, _ b: String) {
            if root[a] == nil { root[a] = a }
            if root[b] == nil { root[b] = b }
            root[find(b)] = find(a)
        }
        for (a, b) in pairs { join(a, b) }
        for (_, same) in Dictionary(grouping: songs.keys, by: Planner.loose) where same.count > 1 && !Planner.loose(same[0]).isEmpty {
            for n in same.dropFirst() { join(same[0], n) }
        }
        return Dictionary(grouping: root.keys, by: find).values
            .map { names in ArtistGroup(names: names.sorted { (songs[$0] ?? 0, $1) > (songs[$1] ?? 0, $0) },
                                        songs: names.reduce(into: [:]) { $0[$1] = songs[$1] ?? 0 }) }
            .filter { !$0.inUse.isEmpty }
            .sorted { ($0.inUse.count > 1 ? 0 : 1, $0.names[0]) < ($1.inUse.count > 1 ? 0 : 1, $1.names[0]) }
    }

    /// A planned change with the kept names put back: fields that end up as they are now are dropped.
    public static func apply(_ map: [String: String], to change: TrackChange) -> TrackChange? {
        guard !map.isEmpty else { return change }
        var c = change
        for (f, v) in change.after {
            let kept = rename(v, field: f, map)
            if kept == change.before[f] { c.after[f] = nil; c.before[f] = nil } else { c.after[f] = kept }
        }
        return c.after.isEmpty ? nil : c
    }
}
