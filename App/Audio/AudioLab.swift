import Foundation

/// The Audio Lab's state: the effects in use, which preset they came from, and the presets you saved.
/// Every change goes straight to the engine and is remembered for next time.
@MainActor
final class AudioLab: ObservableObject {
    @Published private(set) var effects: Effects
    @Published private(set) var presetName: String?
    @Published private(set) var saved: [EffectsPreset]

    private let engine: PlaybackEngine
    private let defaults: UserDefaults
    private static let effectsKey = "lab.effects", presetKey = "lab.preset", savedKey = "lab.saved"

    init(engine: PlaybackEngine, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        let decoder = JSONDecoder()
        effects = defaults.data(forKey: Self.effectsKey).flatMap { try? decoder.decode(Effects.self, from: $0) } ?? .flat
        presetName = defaults.string(forKey: Self.presetKey) ?? "Flat"
        saved = defaults.data(forKey: Self.savedKey).flatMap { try? decoder.decode([EffectsPreset].self, from: $0) } ?? []
        engine.apply(effects)
    }

    var presets: [EffectsPreset] { EffectsPreset.builtIns + saved }

    var summary: String { effects.summary(named: presetName) }

    func choose(_ preset: EffectsPreset) {
        var e = preset.effects
        e.enabled = true
        set(e, preset: preset.name)
    }

    /// Any change by hand: the preset name goes, as the sound is no longer that preset.
    func update(_ change: (inout Effects) -> Void) {
        var e = effects
        change(&e)
        set(e, preset: nil)
    }

    func setEnabled(_ on: Bool) {
        var e = effects
        e.enabled = on
        set(e, preset: presetName)
    }

    func saveCurrent(as name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !EffectsPreset.builtIns.contains(where: { $0.name == trimmed }) else { return }
        saved.removeAll { $0.name == trimmed }
        saved.append(EffectsPreset(name: trimmed, effects: effects))
        presetName = trimmed
        persist()
    }

    func delete(_ preset: EffectsPreset) {
        saved.removeAll { $0.name == preset.name }
        if presetName == preset.name { presetName = nil }
        persist()
    }

    private func set(_ e: Effects, preset: String?) {
        effects = e
        presetName = preset
        engine.apply(e)
        persist()
    }

    private func persist() {
        let encoder = JSONEncoder()
        defaults.set(try? encoder.encode(effects), forKey: Self.effectsKey)
        defaults.set(presetName, forKey: Self.presetKey)
        defaults.set(try? encoder.encode(saved), forKey: Self.savedKey)
    }
}
