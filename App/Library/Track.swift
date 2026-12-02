import Foundation

/// One song in the library. Its id is its file's name inside the library's Music folder.
struct Track: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var addedAt: Date
    var hasArtwork: Bool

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
