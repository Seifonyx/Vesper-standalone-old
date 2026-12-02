import SwiftUI

@main
struct VesperApp: App {
    @StateObject private var library: LibraryStore
    @StateObject private var player: Player
    @StateObject private var lab: AudioLab
    @StateObject private var servers: ServerStore
    @StateObject private var downloads: DownloadStore
    @StateObject private var radio: RadioStore
    @StateObject private var podcasts: PodcastStore
    @StateObject private var spotify: SpotifyStore

    init() {
        let library = LibraryStore()
        let player = Player(library: library)
        let servers = ServerStore()
        let downloads = DownloadStore()
        ServerStore.shared = servers
        player.resolver = MediaResolver(library: library, servers: servers, downloads: downloads)
        let spotify = SpotifyStore()
        player.spotify = spotify
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
        _lab = StateObject(wrappedValue: AudioLab(engine: player.engine))
        _servers = StateObject(wrappedValue: servers)
        _downloads = StateObject(wrappedValue: downloads)
        _radio = StateObject(wrappedValue: RadioStore())
        _podcasts = StateObject(wrappedValue: PodcastStore())
        _spotify = StateObject(wrappedValue: spotify)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(lab)
                .environmentObject(servers)
                .environmentObject(downloads)
                .environmentObject(radio)
                .environmentObject(podcasts)
                .environmentObject(spotify)
                .preferredColorScheme(.dark)
                .tint(Theme.sky)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["VESPER_DEMO"] == "1" {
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
