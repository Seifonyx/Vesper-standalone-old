import AVFoundation
import SwiftUI
import UIKit

/// The songs on this phone. Files live in Documents/Music (also visible in the Files app, so songs can be dropped in
/// there too); the index of what they are is library.json beside it, and cover art is cached in Artwork/.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var recentIDs: [String] = []
    /// Songs, stations and episodes played from elsewhere, so Home can show them again.
    @Published private(set) var recentElsewhere: [Track] = []
    @Published private(set) var isImporting = false

    let musicFolder: URL
    private let indexURL: URL
    private let artworkFolder: URL
    private let recentURL: URL
    private let elsewhereURL: URL
    private var artworkCache: [String: UIImage] = [:]

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "alac", "mp4"]

    init(root: URL? = nil) {
        let fm = FileManager.default
        let base = root ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = root ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        musicFolder = base.appendingPathComponent("Music", isDirectory: true)
        indexURL = support.appendingPathComponent("library.json")
        recentURL = support.appendingPathComponent("recent.json")
        elsewhereURL = support.appendingPathComponent("recent-elsewhere.json")
        artworkFolder = support.appendingPathComponent("Artwork", isDirectory: true)
        for folder in [musicFolder, artworkFolder, support] {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        if let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode([Track].self, from: data) {
            tracks = saved
        }
        if let data = try? Data(contentsOf: recentURL), let saved = try? JSONDecoder().decode([String].self, from: data) {
            recentIDs = saved
        }
        if let data = try? Data(contentsOf: elsewhereURL), let saved = try? JSONDecoder().decode([Track].self, from: data) {
            recentElsewhere = saved
        }
    }

    // MARK: Reading

    func url(of track: Track) -> URL { musicFolder.appendingPathComponent(track.id) }

    func track(id: String) -> Track? { tracks.first { $0.id == id } }

    var songs: [Track] { tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

    var recentlyAdded: [Track] { tracks.sorted { $0.addedAt > $1.addedAt } }

    var recentlyPlayed: [Track] {
        recentIDs.compactMap { id in track(id: id) ?? recentElsewhere.first { $0.id == id } }
    }

    var albums: [Album] {
        Dictionary(grouping: tracks) { "\($0.album)\u{1F}\($0.artist)" }
            .map { _, items in Album(title: items[0].album, artist: items[0].artist, tracks: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var artists: [Artist] {
        Dictionary(grouping: tracks, by: \.artist)
            .map { name, items in Artist(name: name, tracks: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func search(_ text: String) -> [Track] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return songs.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) || $0.album.localizedCaseInsensitiveContains(q) }
    }

    func artwork(for track: Track) -> UIImage? {
        guard track.hasArtwork else { return nil }
        if let image = artworkCache[track.id] { return image }
        guard let image = UIImage(contentsOfFile: artworkURL(track.id).path) else { return nil }
        artworkCache[track.id] = image
        return image
    }

    private func artworkURL(_ id: String) -> URL { artworkFolder.appendingPathComponent(id + ".art") }

    // MARK: Changing

    /// Copies the picked files into the library and reads what they are.
    func importFiles(_ urls: [URL]) async {
        isImporting = true
        defer { isImporting = false }
        let fm = FileManager.default
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            guard Self.audioExtensions.contains(source.pathExtension.lowercased()) else { continue }
            let target = uniqueURL(for: source.lastPathComponent)
            do {
                try fm.copyItem(at: source, to: target)
            } catch {
                continue
            }
            if let track = await Self.readTrack(at: target, artworkTo: artworkURL(target.lastPathComponent)) {
                tracks.removeAll { $0.id == track.id }
                tracks.append(track)
            }
        }
        save()
    }

    /// Picks up files put in the Music folder from the Files app, and forgets files that are gone.
    func rescan() async {
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: musicFolder.path)) ?? [])
            .filter { Self.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let known = Set(tracks.map(\.id))
        var changed = false
        if tracks.contains(where: { !names.contains($0.id) }) {
            tracks.removeAll { !names.contains($0.id) }
            changed = true
        }
        for name in names.subtracting(known).sorted() {
            let url = musicFolder.appendingPathComponent(name)
            if let track = await Self.readTrack(at: url, artworkTo: artworkURL(name)) {
                tracks.append(track)
                changed = true
            }
        }
        if changed { save() }
    }

    func remove(_ track: Track) {
        try? FileManager.default.removeItem(at: url(of: track))
        try? FileManager.default.removeItem(at: artworkURL(track.id))
        tracks.removeAll { $0.id == track.id }
        recentIDs.removeAll { $0 == track.id }
        save()
    }

    func markPlayed(_ track: Track) {
        recentIDs.removeAll { $0 == track.id }
        recentIDs.insert(track.id, at: 0)
        if recentIDs.count > 30 { recentIDs.removeLast(recentIDs.count - 30) }
        try? JSONEncoder().encode(recentIDs).write(to: recentURL, options: .atomic)
        if track.source != .file {
            recentElsewhere.removeAll { $0.id == track.id || !recentIDs.contains($0.id) }
            recentElsewhere.insert(track, at: 0)
            try? JSONEncoder().encode(recentElsewhere).write(to: elsewhereURL, options: .atomic)
        }
    }

    /// Empties the library (the demo library for tests starts from nothing).
    func removeAll() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: musicFolder.path)) ?? [] {
            try? fm.removeItem(at: musicFolder.appendingPathComponent(name))
        }
        try? fm.removeItem(at: artworkFolder)
        try? fm.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        tracks = []
        recentIDs = []
        recentElsewhere = []
        try? fm.removeItem(at: elsewhereURL)
        artworkCache = [:]
        save()
        try? JSONEncoder().encode(recentIDs).write(to: recentURL, options: .atomic)
    }

    private func save() {
        try? JSONEncoder().encode(tracks).write(to: indexURL, options: .atomic)
    }

    private func uniqueURL(for name: String) -> URL {
        var url = musicFolder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = musicFolder.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: Metadata

    /// What a file is: its tags where it has them, its name where it does not.
    nonisolated static func readTrack(at url: URL, artworkTo artURL: URL) async -> Track? {
        let asset = AVURLAsset(url: url)
        guard let (duration, items) = try? await asset.load(.duration, .commonMetadata) else { return nil }
        func string(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first,
                  let value = try? await item.load(.stringValue) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let guess = Track.guess(fromFileName: url.lastPathComponent)
        let title = await string(.commonIdentifierTitle) ?? guess.title
        let artist = await string(.commonIdentifierArtist) ?? guess.artist ?? Track.unknownArtist
        let album = await string(.commonIdentifierAlbumName) ?? Track.unknownAlbum
        var hasArtwork = false
        if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue), let image = UIImage(data: data) {
            let side: CGFloat = 600
            let scale = min(1, side / max(image.size.width, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let small = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            if let jpeg = small.jpegData(compressionQuality: 0.85), (try? jpeg.write(to: artURL, options: .atomic)) != nil {
                hasArtwork = true
            }
        }
        let seconds = duration.seconds.isFinite ? duration.seconds : 0
        return Track(id: url.lastPathComponent, title: title, artist: artist, album: album, duration: seconds,
                     addedAt: Date(), hasArtwork: hasArtwork)
    }
}
