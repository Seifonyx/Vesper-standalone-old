import AVFoundation
import MediaPlayer
import SwiftUI

/// What the screens talk to: the queue, the audio outputs, the audio session, and the Lock Screen and Control Center.
///
/// A song plays through one of these outputs:
/// - the engine (files, downloaded server songs and episodes): every Audio Lab effect;
/// - the engine in live mode (MP3 and AAC radio): every effect but speed;
/// - the system player (HLS radio, songs still downloading): no effects, and a downloading song moves over to the
///   engine at the same spot once its file is complete;
/// - the Spotify app (Spotify songs), told what to play through Spotify's API: no effects. Each run of Spotify songs in
///   the queue is handed over at once, so Spotify carries on by itself while Vesper is in the background.
@MainActor
final class Player: ObservableObject {
    enum Output: Equatable { case engine, live, stream, spotify }

    @Published private(set) var queue = PlayQueue()
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var lastError: String?
    @Published private(set) var isLoading = false
    @Published private(set) var output: Output = .engine
    /// The song a radio station says is on.
    @Published private(set) var liveTitle: String?

    let engine = PlaybackEngine()
    private let library: LibraryStore
    /// Set by the app once the sources exist; files play without it.
    var resolver: MediaResolver?
    /// Set by the app; Spotify songs need it.
    var spotify: SpotifyStore?
    private var spotifyTimer: Timer?
    private var spotifyRun: [String] = []
    private var lastSpotifyProgress: TimeInterval = 0
    private var polling = false
    private let stream = StreamPlayer()
    private var live: LiveStream?
    private var liveReady = false
    private var loadGeneration = 0
    private var handoff: Task<Void, Never>?
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []

    var current: Track? { queue.current }
    var isLive: Bool { output == .live }
    /// Whether the Audio Lab reaches what is playing now.
    var effectsReach: Bool { output == .engine || output == .live }

    init(library: LibraryStore) {
        self.library = library
        engine.onFinished = { [weak self] in self?.songEnded() }
        stream.onEnd = { [weak self] in self?.songEnded() }
        stream.onFail = { [weak self] text in self?.fail("Couldn't play this: \(text)") }
        setUpRemoteCommands()
        observeSession()
    }

    // MARK: Playing

    func play(_ tracks: [Track], startAt index: Int, shuffle: Bool? = nil) {
        queue.start(tracks, at: index, shuffle: shuffle)
        startCurrent(playing: true)
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil, !isLoading else { return }
        do {
            // Spotify plays its own sound: taking the audio session would stop it.
            if output != .spotify { try activateSession() }
            switch output {
            case .engine: try engine.play()
            case .stream: stream.play()
            case .live:
                // A station picks up where it is now, not where you paused.
                if live == nil, let track = current, let url = track.remoteURL { startLive(url) }
            case .spotify:
                spotifyCommand { try await $0.resume() }
                startSpotifyPolling()
            }
            isPlaying = true
            lastError = nil
        } catch {
            isPlaying = false
            lastError = "Couldn't start the sound: \(error.localizedDescription)"
        }
        refresh()
    }

    func pause() {
        switch output {
        case .engine: engine.pause()
        case .stream: stream.pause()
        case .live:
            live?.stop()
            live = nil
            engine.endLive()
        case .spotify:
            spotifyCommand { try await $0.pause() }
        }
        isPlaying = false
        refresh()
    }

    func next() {
        guard queue.skipForward() != nil else { finishQueue(); return }
        startCurrent(playing: true)
    }

    /// Back to this song's start when it has played past 3 seconds, else the song before.
    func previous() {
        if position > 3 && !isLive {
            seek(to: 0)
            return
        }
        queue.skipBack()
        startCurrent(playing: true)
    }

    func seek(to seconds: TimeInterval) {
        switch output {
        case .engine:
            engine.seek(to: seconds)
            position = engine.currentTime
        case .stream:
            stream.seek(to: seconds)
            position = seconds
        case .spotify:
            position = seconds
            lastSpotifyProgress = seconds
            spotifyCommand { try await $0.seek(to: seconds) }
        case .live:
            return
        }
        refresh()
    }

    func jump(to index: Int) {
        guard queue.jump(to: index) != nil else { return }
        startCurrent(playing: true)
    }

    func toggleShuffle() { queue.setShuffle(!queue.shuffled) }

    func cycleRepeat() { queue.repeatMode = queue.repeatMode.next }

    // MARK: Inside

    private func stopOutputs() {
        if output == .spotify {
            stopSpotifyPolling()
            // Another song is starting: Spotify stops, unless the next one is Spotify's too (that replaces it anyway).
            if current?.source != .spotify, isPlaying { spotifyCommand { try await $0.pause() } }
        }
        handoff?.cancel()
        handoff = nil
        live?.stop()
        live = nil
        engine.endLive()
        engine.stop()
        stream.stop()
    }

    private func startCurrent(playing: Bool) {
        guard let track = current else { return }
        loadGeneration += 1
        let generation = loadGeneration
        stopOutputs()
        library.markPlayed(track)
        lastError = nil
        liveTitle = nil
        position = 0
        duration = track.duration
        isLoading = false
        if track.source == .file {
            playFile(library.url(of: track), playing: playing)
            return
        }
        guard let resolver else {
            fail("Couldn't open \(track.title).")
            return
        }
        isLoading = true
        isPlaying = playing
        refresh()
        Task {
            do {
                let playable = try await resolver.resolve(track)
                guard generation == loadGeneration else { return }
                isLoading = false
                switch playable {
                case .file(let url):
                    playFile(url, playing: playing)
                case .live(let url):
                    output = .live
                    duration = 0
                    if playing { resume() } else { isPlaying = false; refresh() }
                    _ = url
                case .stream(let url, let pending):
                    output = .stream
                    stream.load(url)
                    if playing { resume() } else { isPlaying = false; refresh() }
                    if let pending {
                        handoff = Task { [weak self] in
                            guard let file = try? await pending.value else { return }
                            guard let self, generation == self.loadGeneration, self.output == .stream else { return }
                            self.handOff(to: file)
                        }
                    }
                case .spotify:
                    startSpotify(playing: playing)
                }
            } catch {
                guard generation == loadGeneration else { return }
                fail("Couldn't play \(track.title): \(error.localizedDescription)")
            }
        }
    }

    private func playFile(_ url: URL, playing: Bool) {
        guard let track = current else { return }
        do {
            try engine.load(url)
            output = .engine
            duration = engine.duration > 0 ? engine.duration : track.duration
            if playing { resume() } else { isPlaying = false; refresh() }
        } catch {
            fail("Couldn't open \(track.title).")
        }
    }

    /// The download finished while the system player streamed it: carry on in the engine from the same spot.
    private func handOff(to file: URL) {
        let at = stream.currentTime
        let playing = isPlaying
        do {
            try engine.load(file)
            stream.stop()
            output = .engine
            duration = engine.duration
            engine.seek(to: at)
            if playing { try engine.play() }
        } catch {
            return
        }
        refresh()
    }

    private func startLive(_ url: URL) {
        let station = LiveStream()
        let generation = loadGeneration
        liveReady = false
        station.onBuffer = { [weak self] buffer in
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration, self.live === station else { return }
                if !self.liveReady {
                    do {
                        try self.engine.startLive(format: buffer.format)
                        self.liveReady = true
                    } catch {
                        self.fail("Couldn't start the sound: \(error.localizedDescription)")
                        return
                    }
                }
                self.engine.scheduleLive(buffer)
            }
        }
        station.onTitle = { [weak self] title in
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration else { return }
                self.liveTitle = title
                self.nowPlayingID = nil
                self.updateNowPlaying()
            }
        }
        station.onEnd = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration, self.live === station else { return }
                self.live = nil
                self.engine.endLive()
                self.fail(error.map { "The station stopped: \($0.localizedDescription)" } ?? "The station stopped.")
            }
        }
        live = station
        station.start(url)
    }

    private func fail(_ text: String) {
        isLoading = false
        isPlaying = false
        lastError = text
        refresh()
    }

    private func songEnded() {
        if queue.advanceAfterEnd() != nil {
            startCurrent(playing: true)
        } else {
            finishQueue()
        }
    }

    private func finishQueue() {
        stopOutputs()
        isPlaying = false
        // Back to the first song, ready to play again.
        if queue.jump(to: 0) != nil, let track = current, track.source == .file {
            try? engine.load(library.url(of: track))
            output = .engine
            duration = engine.duration
        }
        position = 0
        refresh()
    }

    private func refresh() {
        ticker?.invalidate()
        if isPlaying {
            ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        }
        tick()
    }

    private func tick() {
        switch output {
        case .engine: position = engine.currentTime
        case .stream:
            position = stream.currentTime
            if stream.duration > 0 { duration = stream.duration }
        case .live: position = engine.liveTime
        // Between Spotify's answers the clock runs on by itself.
        case .spotify: if isPlaying && duration > 0 { position = min(duration, position + 0.25) }
        }
        updateNowPlaying()
    }

    // MARK: Spotify

    private func startSpotify(playing: Bool) {
        output = .spotify
        lastSpotifyProgress = 0
        // Spotify plays its own sound; Vesper's session steps aside so it isn't cut off.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard playing else {
            isPlaying = false
            refresh()
            return
        }
        guard let spotify, spotify.isSignedIn else {
            fail("Connect Spotify first: Home › Spotify.")
            return
        }
        let run = upcomingSpotifyRun()
        spotifyRun = run
        isLoading = true
        let generation = loadGeneration
        Task {
            do {
                try await spotify.play(uris: run)
                guard generation == loadGeneration else { return }
                isLoading = false
                isPlaying = true
                lastError = nil
                startSpotifyPolling()
                refresh()
            } catch {
                guard generation == loadGeneration else { return }
                fail(error.localizedDescription)
            }
        }
    }

    /// This Spotify song and the Spotify songs right after it in the queue, up to the next song from elsewhere.
    func upcomingSpotifyRun() -> [String] {
        guard let i = queue.index else { return [] }
        var uris: [String] = []
        for track in queue.order[i...] {
            guard track.source == .spotify, let uri = track.remoteID else { break }
            uris.append(uri)
            if uris.count == 100 { break }
        }
        return uris
    }

    private func spotifyCommand(_ command: @escaping (SpotifyStore) async throws -> Void) {
        guard let spotify else { return }
        Task {
            do {
                try await command(spotify)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func startSpotifyPolling() {
        spotifyTimer?.invalidate()
        spotifyTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pollSpotify() }
        }
    }

    private func stopSpotifyPolling() {
        spotifyTimer?.invalidate()
        spotifyTimer = nil
    }

    /// Keeps Vesper in step with Spotify: its clock, play/pause, which song of the run it reached, and when it ends.
    private func pollSpotify() async {
        guard output == .spotify, let spotify, !polling else { return }
        polling = true
        defer { polling = false }
        let generation = loadGeneration
        guard let state = try? await spotify.state(), generation == loadGeneration, output == .spotify else { return }
        let onOurSong = state.uri == current?.remoteID
        if let uri = state.uri, !onOurSong, spotifyRun.contains(uri), let i = queue.index,
           let at = queue.order[i...].firstIndex(where: { $0.remoteID == uri }) {
            // Spotify moved on to a later song of the run by itself: follow it in the queue.
            _ = queue.jump(to: at)
            if let track = current { library.markPlayed(track) }
            duration = state.duration ?? current?.duration ?? 0
            lastSpotifyProgress = 0
        } else if !onOurSong || (!state.isPlaying && state.progress < 1) {
            // The run's last song finished: Spotify stopped, or went on to something of its own.
            let wasNearEnd = duration > 0 && lastSpotifyProgress >= duration - 4
            if wasNearEnd {
                lastSpotifyProgress = 0
                songEnded()
                return
            }
        }
        position = state.progress
        isPlaying = state.isPlaying
        if let d = state.duration, d > 0 { duration = d }
        lastSpotifyProgress = state.progress
    }

    // MARK: Audio session

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try session.setActive(true)
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    if self.isLive { self.pause() }
                    self.isPlaying = false
                    self.refresh()
                } else if options.contains(.shouldResume) {
                    self.resume()
                }
            }
        })
        // Headphones out: pause, as every player does.
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in self?.pause() }
        })
        // The engine stops itself when the output changes; start it again where it was.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine.engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                switch self.output {
                case .engine:
                    let at = self.engine.currentTime
                    self.engine.seek(to: at)
                    self.resume()
                case .live:
                    self.pause()
                    self.resume()
                case .stream, .spotify:
                    break
                }
            }
        })
    }

    // MARK: Lock Screen and Control Center

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: e.positionTime)
            return .success
        }
    }

    private var nowPlayingID: String?

    /// Made outside the main actor: the system asks for the picture from a queue of its own.
    nonisolated private static func lockScreenArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current, output != .spotify else {
            center.nowPlayingInfo = nil
            nowPlayingID = nil
            return
        }
        var info = center.nowPlayingInfo ?? [:]
        if nowPlayingID != track.id {
            nowPlayingID = track.id
            info = [
                MPMediaItemPropertyTitle: liveTitle ?? track.title,
                MPMediaItemPropertyArtist: liveTitle == nil ? track.artist : track.title,
                MPMediaItemPropertyAlbumTitle: track.album,
                MPNowPlayingInfoPropertyIsLiveStream: track.isLive,
            ]
            if let image = library.artwork(for: track) {
                info[MPMediaItemPropertyArtwork] = Self.lockScreenArtwork(image)
            } else if let url = artworkURL(for: track) {
                let id = track.id
                Task { [weak self] in
                    guard let image = await ImageLoader.shared.image(for: url), let self, self.current?.id == id else { return }
                    var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                    info[MPMediaItemPropertyArtwork] = Self.lockScreenArtwork(image)
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                }
            }
        }
        if !track.isLive { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        // The Lock Screen's clock runs at the Lab's speed.
        let rate = output == .engine && engine.effects.enabled ? Double(engine.effects.speed) : 1
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}

/// A cover's address for a track that has one somewhere else.
@MainActor
func artworkURL(for track: Track) -> URL? {
    switch track.source {
    case .server: ServerStore.shared?.artworkURL(for: track)
    case .file: nil
    default: track.artworkRef.flatMap(URL.init(string:))
    }
}
