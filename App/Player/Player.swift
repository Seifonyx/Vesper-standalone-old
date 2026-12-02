import AVFoundation
import MediaPlayer
import SwiftUI

/// What the screens talk to: the queue, the engine, the audio session, and the Lock Screen and Control Center.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue = PlayQueue()
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var lastError: String?

    let engine = PlaybackEngine()
    private let library: LibraryStore
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []

    var current: Track? { queue.current }

    init(library: LibraryStore) {
        self.library = library
        engine.onFinished = { [weak self] in self?.songEnded() }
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
        guard current != nil else { return }
        do {
            try activateSession()
            try engine.play()
            isPlaying = true
            lastError = nil
        } catch {
            isPlaying = false
            lastError = "Couldn't start the sound: \(error.localizedDescription)"
        }
        refresh()
    }

    func pause() {
        engine.pause()
        isPlaying = false
        refresh()
    }

    func next() {
        guard queue.skipForward() != nil else { finishQueue(); return }
        startCurrent(playing: true)
    }

    /// Back to this song's start when it has played past 3 seconds, else the song before.
    func previous() {
        if position > 3 {
            seek(to: 0)
            return
        }
        queue.skipBack()
        startCurrent(playing: true)
    }

    func seek(to seconds: TimeInterval) {
        engine.seek(to: seconds)
        position = engine.currentTime
        refresh()
    }

    func jump(to index: Int) {
        guard queue.jump(to: index) != nil else { return }
        startCurrent(playing: true)
    }

    func toggleShuffle() { queue.setShuffle(!queue.shuffled) }

    func cycleRepeat() { queue.repeatMode = queue.repeatMode.next }

    // MARK: Inside

    private func startCurrent(playing: Bool) {
        guard let track = current else { return }
        do {
            try engine.load(library.url(of: track))
            duration = engine.duration > 0 ? engine.duration : track.duration
            position = 0
            library.markPlayed(track)
            lastError = nil
            if playing { resume() } else { refresh() }
        } catch {
            lastError = "Couldn't open \(track.title)."
            isPlaying = false
            refresh()
        }
    }

    private func songEnded() {
        if queue.advanceAfterEnd() != nil {
            startCurrent(playing: true)
        } else {
            finishQueue()
        }
    }

    private func finishQueue() {
        engine.stop()
        isPlaying = false
        // Back to the first song, ready to play again.
        if queue.jump(to: 0) != nil, let track = current {
            try? engine.load(library.url(of: track))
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
        position = engine.currentTime
        updateNowPlaying()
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
                let at = self.engine.currentTime
                self.engine.seek(to: at)
                self.resume()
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
        guard let track = current else {
            center.nowPlayingInfo = nil
            nowPlayingID = nil
            return
        }
        var info = center.nowPlayingInfo ?? [:]
        if nowPlayingID != track.id {
            nowPlayingID = track.id
            info = [
                MPMediaItemPropertyTitle: track.title,
                MPMediaItemPropertyArtist: track.artist,
                MPMediaItemPropertyAlbumTitle: track.album,
            ]
            if let image = library.artwork(for: track) {
                info[MPMediaItemPropertyArtwork] = Self.lockScreenArtwork(image)
            }
        }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        // The Lock Screen's clock runs at the Lab's speed.
        let rate = engine.effects.enabled ? Double(engine.effects.speed) : 1
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}
