import SwiftUI

@main
struct AlcyoneApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .tint(Theme.sky)
        }
    }
}
