import Foundation

/// Songs and episodes from servers and podcasts, as files: kept ones (downloaded for offline) in Application Support,
/// passing ones (fetched to play with effects) in Caches, which iOS may empty.
@MainActor
final class DownloadStore: ObservableObject {
    @Published private(set) var kept: [Track] = []
    @Published private(set) var active: Set<String> = []

    let keptFolder: URL
    let cacheFolder: URL
    private let indexURL: URL
    private let session: URLSession
    private var inFlight: [String: Task<URL, Error>] = [:]
    static let cacheLimit = 40

    init(root: URL? = nil, session: URLSession = .shared) {
        let fm = FileManager.default
        let support = root ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = root ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        keptFolder = support.appendingPathComponent("Downloads", isDirectory: true)
        cacheFolder = caches.appendingPathComponent("Stream", isDirectory: true)
        indexURL = support.appendingPathComponent("downloads.json")
        self.session = session
        for f in [keptFolder, cacheFolder] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        if let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode([Track].self, from: data) {
            kept = saved.filter { fm.fileExists(atPath: keptFolder.appendingPathComponent(Self.fileName(for: $0)).path) }
        }
    }

    /// A safe, stable file name for a track: its id with anything odd replaced, and its type.
    static func fileName(for track: Track, remote: URL? = nil) -> String {
        let safe = String(track.id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }.suffix(120))
        var ext = track.format ?? remote?.pathExtension.lowercased() ?? ""
        if ext.isEmpty || ext.count > 5 || !playableFormats.contains(ext) { ext = "mp3" }
        return safe + "." + ext
    }

    func isKept(_ track: Track) -> Bool { kept.contains { $0.id == track.id } }

    func localURL(for track: Track) -> URL? {
        let fm = FileManager.default
        let keptURL = keptFolder.appendingPathComponent(Self.fileName(for: track))
        if isKept(track), fm.fileExists(atPath: keptURL.path) { return keptURL }
        let cached = cacheFolder.appendingPathComponent(Self.fileName(for: track))
        return fm.fileExists(atPath: cached.path) ? cached : nil
    }

    /// Fetches `remote` into the cache (or the kept folder), once even when asked twice at the same time.
    func fetch(_ remote: URL, for track: Track, keep: Bool = false) async throws -> URL {
        if let task = inFlight[track.id] {
            let url = try await task.value
            if keep { return try promote(url, track) }
            return url
        }
        let target = (keep ? keptFolder : cacheFolder).appendingPathComponent(Self.fileName(for: track))
        let session = session
        let task = Task<URL, Error> {
            let (temp, response) = try await session.download(from: remote)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: temp)
                throw SourceError.status(http.statusCode)
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
            return target
        }
        inFlight[track.id] = task
        active.insert(track.id)
        defer {
            inFlight[track.id] = nil
            active.remove(track.id)
        }
        let url = try await task.value
        if keep { remember(track) } else { trimCache() }
        return url
    }

    /// Download for offline, from wherever it would stream.
    func keep(_ track: Track, from remote: URL) async throws {
        if let cached = localURL(for: track), cached.deletingLastPathComponent() == cacheFolder {
            _ = try promote(cached, track)
            return
        }
        _ = try await fetch(remote, for: track, keep: true)
    }

    func remove(_ track: Track) {
        try? FileManager.default.removeItem(at: keptFolder.appendingPathComponent(Self.fileName(for: track)))
        kept.removeAll { $0.id == track.id }
        save()
    }

    private func promote(_ url: URL, _ track: Track) throws -> URL {
        let target = keptFolder.appendingPathComponent(Self.fileName(for: track))
        if url != target {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
        }
        remember(track)
        return target
    }

    private func remember(_ track: Track) {
        kept.removeAll { $0.id == track.id }
        kept.insert(track, at: 0)
        save()
    }

    /// Keeps the newest few passing files.
    private func trimCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheFolder, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > Self.cacheLimit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(Self.cacheLimit) { try? fm.removeItem(at: url) }
    }

    private func save() {
        try? JSONEncoder().encode(kept).write(to: indexURL, options: .atomic)
    }
}

/// How a track will play.
enum Playable {
    /// A file on the phone: through the engine, every effect.
    case file(URL)
    /// A live MP3 or AAC stream: through the engine, every effect but speed.
    case live(URL)
    /// Streamed by the system player without effects: HLS radio, or a song still downloading (`pending` finishes the
    /// file, and playback moves to the engine then).
    case stream(URL, pending: Task<URL, Error>?)
    /// Played by the Spotify app.
    case spotify(String)
}

/// Turns a track into something to play: the file, a download, or a stream.
@MainActor
final class MediaResolver {
    let library: LibraryStore
    let servers: ServerStore
    let downloads: DownloadStore
    /// How long to wait for a download before streaming instead.
    var patience: TimeInterval = 3

    init(library: LibraryStore, servers: ServerStore, downloads: DownloadStore) {
        self.library = library
        self.servers = servers
        self.downloads = downloads
    }

    func remoteURL(for track: Track) -> URL? {
        switch track.source {
        case .server: servers.streamURL(for: track)
        case .podcast, .radio: track.remoteURL
        case .file, .spotify: nil
        }
    }

    func resolve(_ track: Track) async throws -> Playable {
        switch track.source {
        case .file:
            return .file(library.url(of: track))
        case .spotify:
            guard let uri = track.remoteID else { throw SourceError.message("This Spotify song has no address.") }
            return .spotify(uri)
        case .radio:
            guard let url = track.remoteURL else { throw SourceError.badAddress }
            let path = url.path.lowercased()
            return path.hasSuffix(".m3u8") || track.format == "hls" ? .stream(url, pending: nil) : .live(url)
        case .server, .podcast:
            if let local = downloads.localURL(for: track) { return .file(local) }
            guard let remote = remoteURL(for: track) else {
                throw SourceError.message(track.source == .server ? "That server isn't signed in any more." : "This episode has no audio address.")
            }
            let downloads = downloads
            let task = Task<URL, Error> { try await downloads.fetch(remote, for: track) }
            let wait = UInt64(patience * 1_000_000_000)
            let quick = await withTaskGroup(of: URL?.self) { group -> URL? in
                group.addTask { try? await task.value }
                group.addTask {
                    try? await Task.sleep(nanoseconds: wait)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            if let quick { return .file(quick) }
            return .stream(remote, pending: task)
        }
    }
}
