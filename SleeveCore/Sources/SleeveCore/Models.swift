import Foundation

/// A track as Music.app reports it (library track or playlist entry).
public struct LocalTrack: Codable, Hashable, Sendable {
    public var persistentID: String
    public var name: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var trackNumber: Int
    public var discNumber: Int
    public var duration: Double
    public var genre: String
    /// Music's iCloud status: "subscription" for Apple Music songs, "uploaded", "purchased", "matched" and others
    /// for your own. Nil when Music didn't say (no iCloud Music Library).
    public var cloud: String?

    public init(persistentID: String, name: String, artist: String, album: String, albumArtist: String,
                trackNumber: Int, discNumber: Int, duration: Double, genre: String) {
        self.persistentID = persistentID; self.name = name; self.artist = artist; self.album = album
        self.albumArtist = albumArtist; self.trackNumber = trackNumber; self.discNumber = discNumber
        self.duration = duration; self.genre = genre
    }

    public var albumKey: AlbumKey { AlbumKey(album: album, albumArtist: albumArtist) }

    public func value(_ field: Field) -> String {
        switch field {
        case .name: name
        case .artist: artist
        case .album: album
        case .albumArtist: albumArtist
        }
    }
}

/// Music.app groups an album by album name + album artist; so do we.
public struct AlbumKey: Codable, Hashable, Sendable {
    public var album: String
    public var albumArtist: String

    public init(album: String, albumArtist: String) { self.album = album; self.albumArtist = albumArtist }
}

/// The four fields sleeve rewrites.
public enum Field: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case name, artist, album, albumArtist
}

public enum Region: String, Codable, CaseIterable, Sendable {
    case jp, tw, en
    /// The store whose names are the original ones: English songs keep the US store's.
    public var store: String { self == .en ? "us" : rawValue }
}

/// Why a region was chosen. Weak evidence sends an album to review instead of auto-writing it.
public enum Evidence: String, Codable, Sendable {
    case genre, scriptDiff, singleStore, sameHan
    public var isStrong: Bool { self == .genre || self == .scriptDiff || self == .sameHan }
}

/// One song row from the iTunes Search / Lookup API.
public struct CatalogTrack: Codable, Hashable, Sendable {
    public var wrapperType: String?
    public var trackId: Int?
    public var collectionId: Int?
    public var trackName: String?
    public var artistName: String?
    public var artistId: Int? = nil
    public var collectionName: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var trackTimeMillis: Double?
    public var primaryGenreName: String?
    public var artworkUrl100: String?

    public init(wrapperType: String? = "track", trackId: Int?, collectionId: Int? = nil, trackName: String?,
                artistName: String?, collectionName: String?, trackNumber: Int?, discNumber: Int? = 1,
                trackTimeMillis: Double?, primaryGenreName: String? = nil, artworkUrl100: String? = nil) {
        self.wrapperType = wrapperType; self.trackId = trackId; self.collectionId = collectionId
        self.trackName = trackName; self.artistName = artistName; self.collectionName = collectionName
        self.trackNumber = trackNumber; self.discNumber = discNumber; self.trackTimeMillis = trackTimeMillis
        self.primaryGenreName = primaryGenreName; self.artworkUrl100 = artworkUrl100
    }

    func text(_ field: Field) -> String? {
        switch field {
        case .name: trackName
        case .artist: artistName
        case .album: collectionName
        case .albumArtist: nil
        }
    }
}

public struct TrackChange: Codable, Hashable, Sendable {
    public var persistentID: String
    public var before: [Field: String]
    public var after: [Field: String]
    /// The song's title as Music shows it now, so a change list can say which song an artist change is on.
    /// Nil in records saved by older versions.
    public var title: String? = nil

    public init(persistentID: String, before: [Field: String], after: [Field: String], title: String? = nil) {
        self.persistentID = persistentID; self.before = before; self.after = after; self.title = title
    }
}

public enum AlbumStatus: String, Codable, Sendable {
    case change, partial, noChange, notJPTW, notFound, disabledRegion  // notJPTW: no language Sleeve knows
    case notInStore  // a known language, but the store its names come from doesn't sell it
    case lookupFailed  // the catalog couldn't answer for this album: the next run tries again

    /// A status from a newer Sleeve reads as not found, so one record can't make a whole saved list unreadable.
    public init(from decoder: Decoder) throws {
        self = AlbumStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .notFound
    }
}

/// One song of a local album, enough to spot the same song twice.
public struct Member: Codable, Hashable, Sendable {
    public var id: String
    public var disc: Int
    public var track: Int
    public var cloud: String?
    public var title: String? = nil  // the song's name when the album was read; missing before 3.2

    public init(id: String, disc: Int, track: Int, cloud: String?, title: String? = nil) {
        self.id = id; self.disc = disc; self.track = track; self.cloud = cloud; self.title = title
    }

    /// Streamed from Apple Music, as opposed to your own file (uploaded, matched, purchased or only on this Mac).
    public var isAppleMusic: Bool { cloud == "subscription" }
}

/// The outcome of resolving one local album.
public struct AlbumRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: AlbumKey { key }
    public var key: AlbumKey
    public var displayArtist: String
    public var status: AlbumStatus
    public var region: Region?
    public var evidence: Evidence?
    public var collectionId: Int?
    public var artwork: String?
    public var changes: [TrackChange]
    public var memberIDs: [String] = []
    public var written = false
    /// Where each song sits on the album and whether it's an Apple Music copy. Nil in records saved by older versions.
    public var members: [Member]?

    public init(key: AlbumKey, displayArtist: String, status: AlbumStatus, region: Region? = nil,
                evidence: Evidence? = nil, collectionId: Int? = nil, artwork: String? = nil, changes: [TrackChange] = []) {
        self.key = key; self.displayArtist = displayArtist; self.status = status; self.region = region
        self.evidence = evidence; self.collectionId = collectionId; self.artwork = artwork; self.changes = changes
    }

    /// Without the changes Music already shows: written on another Mac (Music syncs names, not Sleeve's lists)
    /// or by hand. A song missing from `now` keeps its change.
    public func droppingApplied(_ now: [String: LocalTrack]) -> AlbumRecord {
        var r = self
        r.changes.removeAll { c in now[c.persistentID].map { t in c.after.allSatisfy { t.value($0.key) == $0.value } } ?? false }
        return r
    }

    /// Safe to write without a human look: complete album, strong evidence, and artist-only renames
    /// only when the genre itself says the language.
    public var isConfident: Bool {
        guard status == .change, let evidence, evidence.isStrong else { return false }
        return evidence == .genre || changes.contains { $0.after[.name] != nil || $0.after[.album] != nil }
    }

    public func artworkURL(size: Int) -> URL? {
        artwork.flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "\(size)x\(size)")) }
    }
}
