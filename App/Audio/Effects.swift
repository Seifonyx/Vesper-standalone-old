import AVFoundation

/// Everything the Audio Lab sets, as one value: saved, compared, and handed to the engine whole.
struct Effects: Codable, Equatable {
    static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let bandLabels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let gainRange: ClosedRange<Float> = -12...12
    static let speedRange: ClosedRange<Float> = 0.5...1.5

    enum Space: String, Codable, CaseIterable {
        case room = "Room", hall = "Hall", cathedral = "Cathedral"
        var preset: AVAudioUnitReverbPreset {
            switch self {
            case .room: .mediumRoom
            case .hall: .largeHall
            case .cathedral: .cathedral
            }
        }
    }

    var enabled = true
    var eq: [Float] = Array(repeating: 0, count: 10)   // dB per band
    var reverb: Float = 0                               // wet mix, 0-100
    var space: Space = .hall
    var speed: Float = 1                                // 0.5-1.5
    var pitchFollowsSpeed = true                        // slowed records sound lower, as on a turntable
    var bass: Float = 0                                 // dB, 0-12
    var orbit: Float = 0                                // seconds per turn round the head; 0 is off

    static let flat = Effects()

    var isFlat: Bool {
        eq.allSatisfy { $0 == 0 } && reverb == 0 && speed == 1 && bass == 0 && orbit == 0
    }

    /// TimePitch's pitch in cents when it follows the speed: half speed is an octave down.
    var pitchCents: Float { pitchFollowsSpeed ? 1200 * log2(speed) : 0 }

    /// A short line for Now Playing: "Concert Hall · 8D · 0.92×".
    func summary(named name: String?) -> String {
        guard enabled, !isFlat else { return "Effects off" }
        var parts: [String] = [name ?? "Custom"]
        if orbit > 0 { parts.append("8D") }
        if speed != 1 { parts.append(String(format: "%.2f×", speed)) }
        return parts.joined(separator: " · ")
    }
}

struct EffectsPreset: Codable, Identifiable, Equatable {
    var id: String { name }
    var name: String
    var effects: Effects
    var builtIn = false

    static let builtIns: [EffectsPreset] = [
        EffectsPreset(name: "Flat", effects: .flat, builtIn: true),
        EffectsPreset(name: "Concert Hall", effects: Effects(eq: [3, 4, 2, 0, -1, 0, 1, 2, 3, 2], reverb: 35, space: .hall, speed: 0.92, bass: 4, orbit: 12), builtIn: true),
        EffectsPreset(name: "Slowed + reverb", effects: Effects(eq: [4, 5, 3, 1, 0, -1, -2, -3, -3, -4], reverb: 60, space: .cathedral, speed: 0.8, bass: 6), builtIn: true),
        EffectsPreset(name: "Night drive", effects: Effects(eq: [6, 5, 2, -1, -2, 0, 2, 3, 1, 0], reverb: 15, space: .room, bass: 8), builtIn: true),
        EffectsPreset(name: "Vocal", effects: Effects(eq: [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1], reverb: 10, space: .room), builtIn: true),
    ]
}
