import SwiftUI

enum AppTab: String, CaseIterable, Hashable {
    case home = "Home", library = "Library", search = "Search", lab = "Lab"

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .library: "books.vertical"
        case .search: "magnifyingglass"
        case .lab: "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            ForEach(AppTab.allCases, id: \.self) { item in
                NavigationStack {
                    screen(item)
                }
                .tabItem { Label(item.rawValue, systemImage: item.symbol) }
                .tag(item)
            }
        }
    }

    @ViewBuilder private func screen(_ item: AppTab) -> some View {
        switch item {
        case .home: HomeView()
        case .library: LibraryView()
        case .search: SearchView()
        case .lab: LabView()
        }
    }
}

/// The shared frame of a top-level screen: the graphite ground, a faint navy glow, and a large title.
struct Screen<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 140)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Theme.ground
                RadialGradient(colors: [Theme.navy.opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: 260)
                    .frame(width: 520, height: 420)
                    .offset(x: -140, y: -180)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(title)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// What a screen shows before there is anything in it.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Theme.sky)
            Text(title).font(Theme.heading).foregroundStyle(Theme.text)
            Text(message)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}
