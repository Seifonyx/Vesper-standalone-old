import AVFoundation

/// Plays one file at a time through Vesper's own AVAudioEngine graph, where the Audio Lab's effects live:
///
///     player -> speed (TimePitch) -> EQ (10 bands + bass shelf) -> reverb -> spatial feed -> main mixer
///                                                                                \-> 8D (HRTF) -/
///
/// The 8D path is used only while the orbit is on: HRTF needs a mono source, which would fold a stereo song down.
/// `offline` builds the same graph in manual rendering mode, so tests can render audio and measure it.
final class PlaybackEngine {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let timePitch = AVAudioUnitTimePitch()
    let eq = AVAudioUnitEQ(numberOfBands: 11)
    let reverb = AVAudioUnitReverb()
    let feed = AVAudioMixerNode()
    let spatial = AVAudioEnvironmentNode()

    private(set) var file: AVAudioFile?
    private(set) var effects = Effects.flat
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var connectedFormat: AVAudioFormat?
    private var orbitOn = false
    private var orbitTimer: DispatchSourceTimer?
    private var orbitStart = Date()
    /// Playing live radio: audio arrives as buffers, there is no file, and speed stays at 1 (a live stream can't be
    /// played slower or faster than it arrives).
    private(set) var isLive = false
    let offline: Bool

    /// Called on the main queue when the song plays to its end (not when it is stopped or replaced).
    var onFinished: (() -> Void)?

    init(offline: Bool = false) {
        self.offline = offline
        for node in [player, timePitch, eq, reverb, feed, spatial] as [AVAudioNode] { engine.attach(node) }
        for (i, band) in eq.bands.prefix(10).enumerated() {
            band.filterType = .parametric
            band.frequency = Effects.bandFrequencies[i]
            band.bandwidth = 1
            band.gain = 0
            band.bypass = false
        }
        let shelf = eq.bands[10]
        shelf.filterType = .lowShelf
        shelf.frequency = 110
        shelf.gain = 0
        shelf.bypass = false
        reverb.loadFactoryPreset(.largeHall)
        reverb.wetDryMix = 0
        spatial.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
    }

    /// Offline mode: renders on demand at `rate`, stereo. Call before `load`.
    func enableOfflineRendering(rate: Double = 44_100) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
    }

    var duration: TimeInterval {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    var isPlaying: Bool { player.isPlaying }

    /// Where the song is, in seconds of the song (not of the clock: at 0.5× it moves half as fast).
    var currentTime: TimeInterval {
        guard let file else { return 0 }
        let rate = file.processingFormat.sampleRate
        var frame = startFrame
        if let nodeTime = player.lastRenderTime, let playerTime = player.playerTime(forNodeTime: nodeTime) {
            frame += playerTime.sampleTime
        }
        return min(max(0, Double(frame) / rate), duration)
    }

    // MARK: Songs

    /// Opens a song, ready to play from its start. Throws if the file cannot be read.
    func load(_ url: URL) throws {
        let newFile = try AVAudioFile(forReading: url)
        stop()
        if isLive {
            isLive = false
            apply(effects)
        }
        file = newFile
        startFrame = 0
        let format = newFile.processingFormat
        if connectedFormat != format {
            connectedFormat = format
            connect(format: format)
        }
        schedule(from: 0)
    }

    private func connect(format: AVAudioFormat) {
        for node in [player, timePitch, eq, reverb, feed, spatial] as [AVAudioNode] { engine.disconnectNodeOutput(node) }
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: eq, format: format)
        engine.connect(eq, to: reverb, format: format)
        engine.connect(reverb, to: feed, format: format)
        connectFeed()
    }

    /// The feed straight to the mixer, or through the 8D node while the orbit is on.
    private func connectFeed() {
        engine.disconnectNodeOutput(feed)
        engine.disconnectNodeOutput(spatial)
        let rate = connectedFormat?.sampleRate ?? engine.mainMixerNode.outputFormat(forBus: 0).sampleRate
        if orbitOn {
            let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            engine.connect(feed, to: spatial, format: mono)
            engine.connect(spatial, to: engine.mainMixerNode, format: nil)
            feed.renderingAlgorithm = .HRTFHQ
            feed.sourceMode = .pointSource
            feed.reverbBlend = 0
        } else {
            let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            engine.connect(feed, to: engine.mainMixerNode, format: stereo)
        }
    }

    func play() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        player.play()
        updateOrbitTimer()
    }

    func pause() {
        player.pause()
        updateOrbitTimer()
    }

    func stop() {
        generation += 1
        player.stop()
        updateOrbitTimer()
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

    // MARK: Live radio

    /// Gets ready for live buffers in `format` and starts playing them as they are scheduled.
    func startLive(format: AVAudioFormat) throws {
        stop()
        file = nil
        startFrame = 0
        isLive = true
        if connectedFormat != format {
            connectedFormat = format
            connect(format: format)
        }
        apply(effects)
        try play()
    }

    func scheduleLive(_ buffer: AVAudioPCMBuffer) {
        guard isLive else { return }
        player.scheduleBuffer(buffer, completionHandler: nil)
    }

    /// Leaves live mode (the station stopped or something else plays).
    func endLive() {
        guard isLive else { return }
        stop()
        isLive = false
        apply(effects)
    }

    /// Seconds of live audio played.
    var liveTime: TimeInterval {
        guard isLive, let nodeTime = player.lastRenderTime, let t = player.playerTime(forNodeTime: nodeTime) else { return 0 }
        return Double(t.sampleTime) / t.sampleRate
    }

    // MARK: Effects

    /// Sets every effect at once. Off (`enabled` false) leaves each unit bypassed, so the song is untouched.
    func apply(_ new: Effects) {
        effects = new
        let on = new.enabled
        for (i, band) in eq.bands.prefix(10).enumerated() {
            band.gain = on ? min(max(new.eq[safe: i] ?? 0, Effects.gainRange.lowerBound), Effects.gainRange.upperBound) : 0
        }
        eq.bands[10].gain = on ? min(max(new.bass, 0), 12) : 0
        eq.bypass = !on || (new.eq.allSatisfy { $0 == 0 } && new.bass == 0)

        let speed = isLive ? 1 : min(max(new.speed, Effects.speedRange.lowerBound), Effects.speedRange.upperBound)
        timePitch.rate = on ? speed : 1
        timePitch.pitch = on && !isLive ? new.pitchCents : 0
        timePitch.bypass = !on || (speed == 1 && new.pitchCents == 0)

        reverb.loadFactoryPreset(new.space.preset)
        reverb.wetDryMix = on ? min(max(new.reverb, 0), 100) : 0
        reverb.bypass = !on || new.reverb == 0

        let wantOrbit = on && new.orbit > 0
        if wantOrbit != orbitOn {
            orbitOn = wantOrbit
            if connectedFormat != nil { connectFeed() }
        }
        updateOrbitTimer()
    }

    /// The 8D source's place on its circle round the listener, `seconds` into the orbit.
    ///
    /// HRTF alone moves low and middle sounds only a few dB between the ears (heads barely shadow long waves), which is
    /// too faint to hear as 8D. So the 3D position is paired with a pan that follows it round: front and back stay
    /// centred, the sides go fully into one ear.
    func placeOrbit(at seconds: Double) {
        guard effects.orbit > 0 else { return }
        let angle = 2 * Double.pi * seconds / Double(effects.orbit)
        let radius = 2.0
        feed.position = AVAudio3DPoint(x: Float(sin(angle) * radius), y: 0, z: Float(-cos(angle) * radius))
        spatial.pan = Float(sin(angle)) * Self.orbitPanDepth
    }

    /// How far the 8D pan reaches at the sides (1 is one ear only).
    static let orbitPanDepth: Float = 0.75

    private func updateOrbitTimer() {
        let run = orbitOn && player.isPlaying && !offline
        if run, orbitTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now(), repeating: .milliseconds(33))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                self.placeOrbit(at: Date().timeIntervalSince(self.orbitStart))
            }
            t.resume()
            orbitTimer = t
        } else if !run, let t = orbitTimer {
            t.cancel()
            orbitTimer = nil
        }
    }

    // MARK: Offline rendering (tests)

    /// Renders `seconds` of output in offline mode, moving the 8D orbit with the rendered time.
    func render(seconds: Double) throws -> AVAudioPCMBuffer {
        let format = engine.manualRenderingFormat
        let total = AVAudioFrameCount(seconds * format.sampleRate)
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: engine.manualRenderingMaximumFrameCount)!
        var rendered: AVAudioFrameCount = 0
        while rendered < total {
            placeOrbit(at: Double(renderedFrames + AVAudioFramePosition(rendered)) / format.sampleRate)
            let n = min(engine.manualRenderingMaximumFrameCount, total - rendered)
            let status = try engine.renderOffline(n, to: chunk)
            guard status == .success else { break }
            for ch in 0..<Int(format.channelCount) {
                memcpy(out.floatChannelData![ch] + Int(rendered), chunk.floatChannelData![ch], Int(chunk.frameLength) * MemoryLayout<Float>.size)
            }
            rendered += chunk.frameLength
        }
        out.frameLength = rendered
        renderedFrames += AVAudioFramePosition(rendered)
        return out
    }

    /// Frames rendered so far in offline mode, at the render rate: the orbit's clock there.
    private var renderedFrames: AVAudioFramePosition = 0
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
