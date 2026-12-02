import SwiftUI

@main
struct AlcyoneApp: App {
    @StateObject private var library: LibraryStore
    @StateObject private var player: Player

    init() {
        let library = LibraryStore()
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: Player(library: library))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(Theme.sky)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["ALCYONE_DEMO"] == "1" {
                        await DemoLibrary.fill(library)
                        return
                    }
                    #endif
                    await library.rescan()
                }
        }
    }
}
