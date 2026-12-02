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
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var lab: AudioLab
    @EnvironmentObject private var servers: ServerStore
    @EnvironmentObject private var downloads: DownloadStore
    @State private var tab: AppTab = .home
    @State private var showingPlayer = false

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
        .modifier(MiniPlayerPlacement(show: player.current != nil, open: { showingPlayer = true }))
        .fullScreenCover(isPresented: $showingPlayer) {
            NowPlayingView()
                .environmentObject(player).environmentObject(library).environmentObject(lab)
                .environmentObject(servers).environmentObject(downloads)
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

/// The mini player: on iOS 26 in the glass bar above the tabs (the system's own place for it), before that just above
/// the tab bar.
struct MiniPlayerPlacement: ViewModifier {
    let show: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        if show {
            if #available(iOS 26.0, *) {
                content.tabViewBottomAccessory { MiniPlayerBar(open: open) }
            } else {
                content.safeAreaInset(edge: .bottom) {
                    MiniPlayerBar(open: open)
                        .frame(height: 60)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.horizontal, 12)
                        .padding(.bottom, 56)
                }
            }
        } else {
            content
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
