import AVFoundation

/// Plays one file at a time through Alcyone's own AVAudioEngine graph:
///
///     player -> [effects, Phase 2] -> main mixer -> output
///
/// Everything the phone plays goes through here, which is what lets the Audio Lab change any song's sound.
final class PlaybackEngine {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()

    private(set) var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var connectedFormat: AVAudioFormat?

    /// Called on the main queue when the song plays to its end (not when it is stopped or replaced).
    var onFinished: (() -> Void)?

    init() {
        engine.attach(player)
    }

    var duration: TimeInterval {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    var isPlaying: Bool { player.isPlaying }

    /// Where the song is, in seconds.
    var currentTime: TimeInterval {
        guard let file else { return 0 }
        let rate = file.processingFormat.sampleRate
        var frame = startFrame
        if let nodeTime = player.lastRenderTime, let playerTime = player.playerTime(forNodeTime: nodeTime) {
            frame += playerTime.sampleTime
        }
        return min(max(0, Double(frame) / rate), duration)
    }

    /// Opens a song, ready to play from its start. Throws if the file cannot be read.
    func load(_ url: URL) throws {
        let newFile = try AVAudioFile(forReading: url)
        stop()
        file = newFile
        startFrame = 0
        let format = newFile.processingFormat
        if connectedFormat != format {
            engine.disconnectNodeOutput(player)
            connect(format: format)
            connectedFormat = format
        }
        schedule(from: 0)
    }

    /// The player's way out, made once per audio format. Phase 2 puts the effects chain here.
    func connect(format: AVAudioFormat) {
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func play() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        player.play()
    }

    func pause() {
        player.pause()
    }

    func stop() {
        generation += 1
        player.stop()
    }

    /// Moves to `seconds`, playing on from there if it was playing.
    func seek(to seconds: TimeInterval) {
        guard let file else { return }
        let wasPlaying = player.isPlaying
        let frame = AVAudioFramePosition(max(0, min(seconds, duration)) * file.processingFormat.sampleRate)
        schedule(from: frame)
        if wasPlaying { player.play() }
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        generation += 1
        let mine = generation
        player.stop()
        startFrame = frame
        let remaining = file.length - frame
        guard remaining > 0 else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == mine else { return }
                self.onFinished?()
            }
            return
        }
        player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(remaining), at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                self.onFinished?()
            }
        }
    }
}
