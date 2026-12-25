import Foundation

/// What you decided about names, shared with Sleeve on your other Macs through iCloud Drive.
/// Only names: Music gives the same song a different ID on every Mac.
public struct SharedMemory: Codable, Equatable, Sendable {
    public var dismissed: Set<AlbumKey> = []   // removed from the not-found list
    public var kept: Set<AlbumKey> = []        // "Keep current names"
    public var artists: [ArtistChoice] = []    // the name kept for an artist
    /// When each decision was made or taken back, so two Macs' files can be merged. Missing from files written by
    /// Sleeve 4.0.1 and older, which also drop it when they save.
    public var stamps: [String: Stamp]? = nil

    public struct Stamp: Codable, Equatable, Sendable {
        public var on: Bool    // false: taken back
        public var date: Date
        public init(on: Bool, date: Date) { self.on = on; self.date = date }
    }

    public init(dismissed: Set<AlbumKey> = [], kept: Set<AlbumKey> = [], artists: [ArtistChoice] = [], stamps: [String: Stamp]? = nil) {
        self.dismissed = dismissed; self.kept = kept; self.artists = artists; self.stamps = stamps
    }

    /// A Mac's first sync: what it decided on its own joins what is already shared. For an artist both decided
    /// about, the shared choice wins.
    public func joined(with local: SharedMemory) -> SharedMemory {
        var out = self
        out.dismissed.formUnion(local.dismissed)
        out.kept.formUnion(local.kept)
        for c in local.artists {
            let names = Set([c.keep] + c.others)
            if !out.artists.contains(where: { !names.isDisjoint(with: [$0.keep] + $0.others) }) { out.artists.append(c) }
        }
        out.stamps = stamps?.merging(local.stamps ?? [:]) { a, b in a.date >= b.date ? a : b } ?? local.stamps
        return out
    }

    static func key(_ list: String, _ k: AlbumKey) -> String { [list, k.album, k.albumArtist].joined(separator: "\u{1F}") }
    /// The same for every choice between the same names, whichever is kept.
    static func key(_ c: ArtistChoice) -> String { (["artist"] + ([c.keep] + c.others).sorted()).joined(separator: "\u{1F}") }

    /// Stamps what differs from `old` with this date: added, taken back, or an artist's other name kept.
    public func stamped(since old: SharedMemory, at when: Date) -> SharedMemory {
        let date = Date(timeIntervalSince1970: when.timeIntervalSince1970.rounded(.down))  // whole seconds, as the file stores them
        var out = self, s = (old.stamps ?? [:]).merging(stamps ?? [:]) { a, b in a.date >= b.date ? a : b }
        for (list, now, then) in [("kept", kept, old.kept), ("dismissed", dismissed, old.dismissed)] {
            for k in now.subtracting(then) { s[Self.key(list, k)] = Stamp(on: true, date: date) }
            for k in then.subtracting(now) { s[Self.key(list, k)] = Stamp(on: false, date: date) }
        }
        for c in old.artists where !artists.contains(c) { s[Self.key(c)] = Stamp(on: false, date: date) }
        for c in artists where !old.artists.contains(c) { s[Self.key(c)] = Stamp(on: true, date: date) }
        out.stamps = s.isEmpty ? nil : s
        return out
    }

    /// Both Macs' decisions, the later one winning where they differ. Without a date on either side, a decision stays.
    public func merged(with other: SharedMemory) -> SharedMemory {
        let mine = stamps ?? [:], theirs = other.stamps ?? [:]
        func stays(_ key: String, _ here: Bool, _ there: Bool) -> Bool {
            let a = mine[key]?.date ?? .distantPast, b = theirs[key]?.date ?? .distantPast
            return a == b ? here || there : a > b ? here : there
        }
        var out = SharedMemory()
        out.kept = kept.union(other.kept).filter { stays(Self.key("kept", $0), kept.contains($0), other.kept.contains($0)) }
        out.dismissed = dismissed.union(other.dismissed).filter { stays(Self.key("dismissed", $0), dismissed.contains($0), other.dismissed.contains($0)) }
        // choices that share a name are about one artist: only the latest stays
        let all = artists.map { (c: $0, date: mine[Self.key($0)]?.date ?? .distantPast, stays: stays(Self.key($0), true, other.artists.contains($0))) }
            + other.artists.map { (c: $0, date: theirs[Self.key($0)]?.date ?? .distantPast, stays: stays(Self.key($0), artists.contains($0), true)) }
        for x in all.filter(\.stays).enumerated().sorted(by: { ($1.element.date, $0.offset) < ($0.element.date, $1.offset) }).map(\.element.c) {
            let names = Set([x.keep] + x.others)
            if !out.artists.contains(where: { !names.isDisjoint(with: [$0.keep] + $0.others) }) { out.artists.append(x) }
        }
        out.artists.sort { $0.keep < $1.keep }
        let s = mine.merging(theirs) { a, b in a.date >= b.date ? a : b }
        out.stamps = s.isEmpty ? nil : s
        return out
    }
}

/// The shared file itself. Reads and writes go through file coordination, so iCloud Drive downloads the file
/// first and doesn't change it halfway. Blocks while it waits: call it off the main thread.
public enum SharedFile {
    /// Merges this Mac's decisions with the file's, writes the result back when the file lacks some of it, and
    /// returns it. `joining` is this Mac's first sync. Throws, and writes nothing, when the file is there but can't be
    /// read: it may hold another Mac's decisions.
    public static func sync(_ file: URL, local: SharedMemory, joining: Bool) throws -> SharedMemory {
        let dir = file.deletingLastPathComponent(), fm = FileManager.default
        // not downloaded yet: iCloud Drive shows a placeholder, and a new file now would replace the real one
        let waiting = dir.appendingPathComponent(".\(file.lastPathComponent).icloud")
        if fm.fileExists(atPath: waiting.path) {
            try fm.startDownloadingUbiquitousItem(at: file)
            throw CocoaError(.ubiquitousFileUnavailable)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var result: Result<SharedMemory, Error> = .failure(CocoaError(.fileReadUnknown)), failure: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forMerging, error: &failure) { url in
            result = Result {
                var found = fm.fileExists(atPath: url.path) ? try read(url) : nil
                // two Macs saved at once: iCloud Drive keeps the other version aside
                let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
                for v in conflicts { if let other = try? read(v.url) { found = found.map { $0.memory.merged(with: other.memory) }.map { ($0, Date()) } ?? other } }
                let next: SharedMemory
                if let (shared, date) = found {
                    if joining { next = shared.joined(with: local) }
                    // an older Sleeve wrote it, without dates: what differs from here was decided when it was saved
                    else { next = local.merged(with: shared.stamps == nil ? shared.stamped(since: local, at: date) : shared) }
                } else {
                    next = local
                }
                if next != found?.memory {
                    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
                    try enc.encode(next).write(to: url, options: .atomic)
                }
                for v in conflicts { v.isResolved = true }
                return next
            }
        }
        if let failure { throw failure }
        return try result.get()
    }

    static func read(_ url: URL) throws -> (memory: SharedMemory, date: Date) {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        // not URL.resourceValues, which can answer with the date of an earlier read
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date ?? Date()
        return (try dec.decode(SharedMemory.self, from: Data(contentsOf: url)), date)
    }
}
