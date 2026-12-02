import AVFoundation
import XCTest
@testable import Vesper

/// Each Audio Lab effect really changes the sound: a test tone is rendered through the engine offline (no speaker,
/// no clock) and the output is measured, with the effect and without it.
@MainActor
final class EffectsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("fx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A stereo-ready engine playing a `hz` tone of `seconds`, with `effects`, rendered for `render` seconds.
    private func rendered(hz: Double, seconds: Double = 4, effects: Effects, render: Double = 1.5, skip: Double = 0.3) throws -> (AVAudioPCMBuffer, PlaybackEngine) {
        let url = folder.appendingPathComponent("tone-\(Int(hz))-\(UUID().uuidString).caf")
        try DemoLibrary.writeTone(to: url, hz: hz, seconds: seconds, rate: 44_100)
        let engine = PlaybackEngine(offline: true)
        try engine.enableOfflineRendering()
        engine.apply(effects)
        try engine.load(url)
        try engine.play()
        if skip > 0 { _ = try engine.render(seconds: skip) }   // past the filters' start
        return (try engine.render(seconds: render), engine)
    }

    private func rms(_ b: AVAudioPCMBuffer, channel: Int = 0, from: Int = 0, to: Int? = nil) -> Double {
        let end = to ?? Int(b.frameLength)
        guard end > from else { return 0 }
        let d = b.floatChannelData![channel]
        var sum = 0.0
        for i in from..<end { sum += Double(d[i]) * Double(d[i]) }
        return sqrt(sum / Double(end - from))
    }

    private func db(_ a: Double, over b: Double) -> Double { 20 * log10(max(a, 1e-9) / max(b, 1e-9)) }

    func testEqualizerBandRaisesItsFrequency() throws {
        var boost = Effects.flat
        boost.eq[1] = 12 // 64 Hz
        let flat = rms(try rendered(hz: 64, effects: .flat).0)
        let up = rms(try rendered(hz: 64, effects: boost).0)
        let gain = db(up, over: flat)
        print("[harness] EQ +12 dB at 64 Hz on a 64 Hz tone: \(String(format: "%+.1f", gain)) dB")
        XCTAssertGreaterThan(gain, 8, "the 64 Hz band raised a 64 Hz tone by \(gain) dB")
    }

    func testEqualizerBandLeavesOtherFrequencies() throws {
        var boost = Effects.flat
        boost.eq[1] = 12 // 64 Hz
        let flat = rms(try rendered(hz: 4000, effects: .flat).0)
        let up = rms(try rendered(hz: 4000, effects: boost).0)
        let gain = db(up, over: flat)
        XCTAssertLessThan(abs(gain), 1.5, "the 64 Hz band changed a 4 kHz tone by \(gain) dB")
    }

    func testBassBoostRaisesLowsOnly() throws {
        var bass = Effects.flat
        bass.bass = 10
        let low = db(rms(try rendered(hz: 50, effects: bass).0), over: rms(try rendered(hz: 50, effects: .flat).0))
        let high = db(rms(try rendered(hz: 3000, effects: bass).0), over: rms(try rendered(hz: 3000, effects: .flat).0))
        print("[harness] bass boost +10: 50 Hz \(String(format: "%+.1f", low)) dB, 3 kHz \(String(format: "%+.1f", high)) dB")
        XCTAssertGreaterThan(low, 6)
        XCTAssertLessThan(abs(high), 1.5)
    }

    func testReverbLeavesATailAfterTheSongEnds() throws {
        var wet = Effects.flat
        wet.reverb = 80
        wet.space = .cathedral
        // A 1 s tone, rendered for 2.5 s: the last second is after the tone.
        let (dryOut, _) = try rendered(hz: 440, seconds: 1, effects: .flat, render: 2.5, skip: 0)
        let (wetOut, _) = try rendered(hz: 440, seconds: 1, effects: wet, render: 2.5, skip: 0)
        let tailStart = Int(1.4 * 44_100)
        let dryTail = rms(dryOut, from: tailStart), wetTail = rms(wetOut, from: tailStart)
        print("[harness] reverb tail after the tone: dry \(dryTail), wet \(wetTail)")
        XCTAssertLessThan(dryTail, 0.001, "no tail without reverb")
        XCTAssertGreaterThan(wetTail, 0.003, "a tail with reverb")
    }

    func testSpeedPlaysTheSongSlower() throws {
        var slow = Effects.flat
        slow.speed = 0.5
        let (_, engine) = try rendered(hz: 440, seconds: 6, effects: slow, render: 2, skip: 0)
        let t = engine.currentTime
        print("[harness] 2 s of output at 0.5x reached \(t) s of the song")
        XCTAssertEqual(t, 1, accuracy: 0.15, "half speed: 2 s of listening is 1 s of song")
    }

    func testPitchFollowsSpeedLowersTheTone() throws {
        var slow = Effects.flat
        slow.speed = 0.5
        slow.pitchFollowsSpeed = true
        let (out, _) = try rendered(hz: 880, effects: slow)
        let f = zeroCrossingFrequency(out)
        print("[harness] 880 Hz at 0.5x with pitch following: \(Int(f)) Hz")
        XCTAssertEqual(f, 440, accuracy: 40, "an octave down")
        slow.pitchFollowsSpeed = false
        let (same, _) = try rendered(hz: 880, effects: slow)
        XCTAssertEqual(zeroCrossingFrequency(same), 880, accuracy: 60, "same pitch when it does not follow")
    }

    func testOrbitMovesTheSoundBetweenEars() throws {
        var orbit = Effects.flat
        orbit.orbit = 2 // one turn every 2 s
        let (out, _) = try rendered(hz: 500, seconds: 4, effects: orbit, render: 2, skip: 0)
        let window = 44_100 / 10
        var balances: [Double] = []
        var start = 0
        while start + window <= Int(out.frameLength) {
            let l = rms(out, channel: 0, from: start, to: start + window)
            let r = rms(out, channel: 1, from: start, to: start + window)
            balances.append(db(l, over: r))
            start += window
        }
        let most = balances.max() ?? 0, least = balances.min() ?? 0
        print("[harness] 8D left/right balance over one turn: \(String(format: "%+.1f", least)) to \(String(format: "%+.1f", most)) dB")
        // A clear swing, well past the few dB HRTF alone gives a 500 Hz tone.
        XCTAssertGreaterThan(most, 8, "the sound goes to the left ear")
        XCTAssertLessThan(least, -8, "and to the right ear")
    }

    func testEffectsOffLeavesTheSongUntouched() throws {
        var off = EffectsPreset.builtIns[1].effects // Concert Hall
        off.enabled = false
        let flat = rms(try rendered(hz: 300, effects: .flat).0)
        let bypassed = rms(try rendered(hz: 300, effects: off).0)
        XCTAssertLessThan(abs(db(bypassed, over: flat)), 0.5, "effects off sounds like no effects")
    }

    func testPresetsAndSavedPresetsAreRemembered() {
        let defaults = UserDefaults(suiteName: "lab-\(UUID().uuidString)")!
        let engine = PlaybackEngine(offline: true)
        let lab = AudioLab(engine: engine, defaults: defaults)
        lab.choose(EffectsPreset.builtIns[2])
        XCTAssertEqual(lab.presetName, "Slowed + reverb")
        XCTAssertEqual(engine.effects.speed, 0.8)
        lab.update { $0.bass = 3 }
        XCTAssertNil(lab.presetName, "a change by hand is no longer the preset")
        lab.saveCurrent(as: "Mine")
        let again = AudioLab(engine: PlaybackEngine(offline: true), defaults: defaults)
        XCTAssertEqual(again.effects.bass, 3)
        XCTAssertEqual(again.presetName, "Mine")
        XCTAssertEqual(again.saved.map(\.name), ["Mine"])
        XCTAssertEqual(again.summary, "Mine · 0.80×")
    }

    /// The frequency of a plain tone, from how often it crosses zero (left channel).
    private func zeroCrossingFrequency(_ b: AVAudioPCMBuffer) -> Double {
        let d = b.floatChannelData![0]
        var crossings = 0
        for i in 1..<Int(b.frameLength) where (d[i - 1] < 0) != (d[i] < 0) { crossings += 1 }
        return Double(crossings) / 2 / (Double(b.frameLength) / b.format.sampleRate)
    }
}
