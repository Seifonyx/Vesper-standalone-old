import SwiftUI

@main
struct AlcyoneApp: App {
    @StateObject private var library: LibraryStore
    @StateObject private var player: Player
    @StateObject private var lab: AudioLab

    init() {
        let library = LibraryStore()
        let player = Player(library: library)
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
        _lab = StateObject(wrappedValue: AudioLab(engine: player.engine))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(lab)
                .preferredColorScheme(.dark)
                .tint(Theme.sky)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["ALCYONE_DEMO"] == "1" {
                        lab.choose(EffectsPreset.builtIns[0])
                        await DemoLibrary.fill(library)
                        return
                    }
                    #endif
                    await library.rescan()
                }
        }
    }
}
