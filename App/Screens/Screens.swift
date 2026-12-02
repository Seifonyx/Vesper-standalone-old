import SwiftUI

struct HomeView: View {
    var body: some View {
        Screen(title: "Home") {
            EmptyState(symbol: "music.note", title: "Nothing played yet",
                       message: "Add music in Library and what you play shows up here.")
        }
    }
}

struct LibraryView: View {
    var body: some View {
        Screen(title: "Library") {
            EmptyState(symbol: "square.and.arrow.down", title: "Your library is empty",
                       message: "Add songs from the Files app to start.")
        }
    }
}

struct SearchView: View {
    var body: some View {
        Screen(title: "Search") {
            EmptyState(symbol: "magnifyingglass", title: "Search your music",
                       message: "Songs, albums and artists from every source.")
        }
    }
}

struct LabView: View {
    var body: some View {
        Screen(title: "Audio Lab") {
            EmptyState(symbol: "slider.horizontal.3", title: "Effects for every song",
                       message: "Equalizer, reverb, speed, bass and 8D.")
        }
    }
}
