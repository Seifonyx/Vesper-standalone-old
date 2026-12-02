import Foundation

/// Where a song plays from. Files are on this phone; the rest stream or download when played.
enum TrackSource: String, Codable, Hashable {
    case file, server, radio, podcast, spotify

    var label: String {
        switch self {
        case .file: "Your files"
        case .server: "Server"
        case .radio: "Radio"
        case .podcast: "Podcast"
        case .spotify: "Spotify"
        }
    }
}

/// One song (or station, or episode). A file's id is its name inside the library's Music folder; anything else has a
/// prefixed id, like "server:<account>:<song>" or "radio:<station>".
struct Track: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var addedAt: Date
    var hasArtwork: Bool
    var source: TrackSource = .file
    /// The server account it belongs to (servers and Spotify).
    var accountID: String?
    /// The id the source knows it by: a server's song id, Plex's file path, a Spotify URI.
    var remoteID: String?
    /// Radio and podcast address. Server addresses carry sign-in details, so they are made when needed, never stored.
    var remoteURL: URL?
    /// A picture address, or for servers the cover's id on that server.
    var artworkRef: String?
    /// The file type when the source says it ("flac", "mp3"), for the downloaded file's name.
    var format: String?

    init(id: String, title: String, artist: String, album: String, duration: TimeInterval, addedAt: Date, hasArtwork: Bool,
         source: TrackSource = .file, accountID: String? = nil, remoteID: String? = nil, remoteURL: URL? = nil,
         artworkRef: String? = nil, format: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.addedAt = addedAt
        self.hasArtwork = hasArtwork
        self.source = source
        self.accountID = accountID
        self.remoteID = remoteID
        self.remoteURL = remoteURL
        self.artworkRef = artworkRef
        self.format = format
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, duration, addedAt, hasArtwork, source, accountID, remoteID, remoteURL, artworkRef, format
    }

    /// Libraries saved before sources existed have none of the new keys: those songs are files.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        hasArtwork = try c.decodeIfPresent(Bool.self, forKey: .hasArtwork) ?? false
        source = try c.decodeIfPresent(TrackSource.self, forKey: .source) ?? .file
        accountID = try c.decodeIfPresent(String.self, forKey: .accountID)
        remoteID = try c.decodeIfPresent(String.self, forKey: .remoteID)
        remoteURL = try c.decodeIfPresent(URL.self, forKey: .remoteURL)
        artworkRef = try c.decodeIfPresent(String.self, forKey: .artworkRef)
        format = try c.decodeIfPresent(String.self, forKey: .format)
    }

    var isLive: Bool { source == .radio }

    static let unknownArtist = "Unknown artist"
    static let unknownAlbum = "Unknown album"

    /// "Artist - Title.mp3" gives both; anything else is the title alone.
    static func guess(fromFileName name: String) -> (title: String, artist: String?) {
        let stem = (name as NSString).deletingPathExtension
        let parts = stem.components(separatedBy: " - ")
        if parts.count >= 2 {
            let artist = parts[0].trimmingCharacters(in: .whitespaces)
            let title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty && !title.isEmpty { return (title, artist) }
        }
        return (stem, nil)
    }
}

struct Album: Identifiable, Hashable {
    var id: String { "\(artist)\u{1F}\(title)" }
    let title: String
    let artist: String
    let tracks: [Track]
    var artworkTrack: Track? { tracks.first(where: \.hasArtwork) ?? tracks.first }
}

struct Artist: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let tracks: [Track]
    var albumCount: Int { Set(tracks.map(\.album)).count }
}

func formatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds.rounded(.down))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
