#if DEBUG
import AVFoundation

/// Test builds only: a few made-up songs (plain tones), so the UI tests have music to play.
/// Launch with ALCYONE_DEMO=1. The names are placeholders.
enum DemoLibrary {
    static let songs: [(file: String, hz: Double, seconds: Double)] = [
        ("Marlow Vey - Afterglow Avenue.caf", 220, 40),
        ("Ines Okafor - Glass Garden.caf", 330, 30),
        ("Juno Park - Static Bloom.caf", 440, 25),
    ]

    @MainActor
    static func fill(_ library: LibraryStore) async {
        library.removeAll()
        for song in songs {
            try? writeTone(to: library.musicFolder.appendingPathComponent(song.file), hz: song.hz, seconds: song.seconds)
        }
        await library.rescan()
    }

    /// A quiet sine tone, mono, 22.05 kHz.
    static func writeTone(to url: URL, hz: Double, seconds: Double, rate: Double = 22_050) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        for i in 0..<Int(frames) { data[i] = Float(0.2 * sin(2 * .pi * hz * Double(i) / rate)) }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
#endif
