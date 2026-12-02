import AuthenticationServices
import SwiftUI

/// Places a screen can go to from the sources row.
enum SourceRoute: Hashable {
    case server(String)
    case addServer
    case radio
    case podcasts
    case downloads
    case spotify
}

struct ServerAlbumRoute: Hashable {
    let accountID: String
    let album: ServerAlbum
}

extension ServerAlbum {
    /// A stand-in track so the shared cover view can show the album's cover.
    func coverTrack(accountID: String) -> Track {
        Track(id: "album:\(accountID):\(id)", title: title, artist: artist, album: title, duration: 0, addedAt: Date(),
              hasArtwork: false, source: .server, accountID: accountID, artworkRef: artworkRef)
    }
}

extension View {
    /// Every source screen, for the root of each tab's navigation.
    func sourceDestinations() -> some View {
        navigationDestination(for: SourceRoute.self) { route in
            switch route {
            case .server(let id): ServerView(accountID: id)
            case .addServer: AddServerView()
            case .radio: RadioView()
            case .podcasts: PodcastsView()
            case .downloads: DownloadsView()
            case .spotify: SpotifyView()
            }
        }
        .navigationDestination(for: SpotifyList.self) { SpotifyListView(list: $0) }
        .navigationDestination(for: ServerAlbumRoute.self) { ServerAlbumView(route: $0) }
        .navigationDestination(for: Podcast.self) { PodcastView(podcast: $0) }
    }
}

// MARK: - The sources row

/// Where music comes from, as tiles along the top of Home.
struct SourcesRow: View {
    @EnvironmentObject private var servers: ServerStore
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                tile("Radio", "dot.radiowaves.left.and.right", .radio, id: "source-radio")
                tile("Podcasts", "mic.fill", .podcasts, id: "source-podcasts")
                tile("Spotify", "music.note.list", .spotify, id: "source-spotify")
                ForEach(servers.accounts) { a in
                    tile(a.name, "server.rack", .server(a.id), id: "source-server")
                }
                if !downloads.kept.isEmpty {
                    tile("Downloads", "arrow.down.circle.fill", .downloads, id: "source-downloads")
                }
                tile("Add a server", "plus", .addServer, id: "source-add-server", quiet: true)
            }
        }
        .scrollClipDisabled()
    }

    private func tile(_ title: String, _ symbol: String, _ route: SourceRoute, id: String, quiet: Bool = false) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.sky)
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 15)
            .frame(height: 40)
            .background(quiet ? Color.clear : Theme.surfaceRaised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.text.opacity(quiet ? 0.22 : 0)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// MARK: - Downloading for offline

/// Download and remove-download, for songs and episodes from elsewhere.
struct DownloadMenu: ViewModifier {
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var player: Player
    let track: Track

    func body(content: Content) -> some View {
        content.contextMenu {
            if track.source == .server || track.source == .podcast {
                if downloads.isKept(track) {
                    Button(role: .destructive) { downloads.remove(track) } label: { Label("Remove download", systemImage: "trash") }
                } else if let remote = player.resolver?.remoteURL(for: track) {
                    Button { Task { try? await downloads.keep(track, from: remote) } } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                }
            }
        }
    }
}

/// A list of tracks from anywhere: tap to play from that one.
struct TrackList: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var downloads: DownloadStore
    let tracks: [Track]
    var subtitle: ((Track) -> String)?

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                Button { player.play(tracks, startAt: i) } label: {
                    HStack(spacing: 0) {
                        TrackRow(track: track, isCurrent: player.current?.id == track.id, subtitle: subtitle?(track))
                        if downloads.active.contains(track.id) {
                            ProgressView().controlSize(.small).padding(.leading, 8)
                        } else if downloads.isKept(track) {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.sky)
                                .padding(.leading, 8).accessibilityLabel("Downloaded")
                        }
                    }
                }
                .buttonStyle(.plain)
                .modifier(DownloadMenu(track: track))
            }
        }
    }
}

/// Loading, failed with a retry, or the content.
struct LoadState: View {
    let loading: Bool
    let error: String?
    let retry: () -> Void

    var body: some View {
        if let error {
            VStack(spacing: 12) {
                EmptyState(symbol: "exclamationmark.triangle", title: "Couldn't load", message: error)
                Button("Try again", action: retry).buttonStyle(.bordered).tint(Theme.sky)
            }
            .frame(maxWidth: .infinity)
        } else if loading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }
}

// MARK: - Servers

struct ServerView: View {
    @EnvironmentObject private var servers: ServerStore
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    @State private var albums: [ServerAlbum] = []
    @State private var loading = false
    @State private var error: String?
    @State private var reachedEnd = false
    @State private var filter = ""
    @State private var confirmRemove = false
    private let page = 200

    private var account: ServerAccount? { servers.account(accountID) }

    private var shown: [ServerAlbum] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return albums }
        return albums.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        Screen(title: account?.name ?? "Server") {
            if let account {
                Text("\(account.kind.label) · \(account.user)").font(Theme.caption).foregroundStyle(Theme.secondary)
            }
            LoadState(loading: loading && albums.isEmpty, error: albums.isEmpty ? error : nil) { Task { await load() } }
            if !loading && error == nil && albums.isEmpty {
                EmptyState(symbol: "square.stack", title: "No albums", message: "This server has no music yet.")
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                ForEach(shown) { album in
                    NavigationLink(value: ServerAlbumRoute(accountID: accountID, album: album)) {
                        VStack(alignment: .leading, spacing: 8) {
                            GeometryReader { g in ArtworkView(track: album.coverTrack(accountID: accountID), size: g.size.width, radius: 12) }
                                .aspectRatio(1, contentMode: .fit)
                            Text(album.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(album.artist).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if !reachedEnd && !albums.isEmpty && filter.isEmpty {
                Button(loading ? "Loading…" : "Load more albums") { Task { await load() } }
                    .buttonStyle(.bordered).tint(Theme.sky).disabled(loading)
                    .frame(maxWidth: .infinity)
            }
        }
        .searchable(text: $filter, prompt: "Filter albums")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove server", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Server options")
            }
        }
        .confirmationDialog("Remove this server from Vesper?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let account { servers.remove(account) }
                dismiss()
            }
        } message: {
            Text("Your music stays on the server. Vesper forgets the address and sign-in.")
        }
        .task { if albums.isEmpty { await load() } }
    }

    private func load() async {
        guard !loading else { return }
        guard let client = servers.client(accountID) else {
            error = "The sign-in for this server is missing. Remove it and add it again."
            return
        }
        loading = true
        defer { loading = false }
        do {
            let more = try await client.albums(offset: albums.count, size: page)
            albums += more
            reachedEnd = more.count < page
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ServerAlbumView: View {
    @EnvironmentObject private var servers: ServerStore
    let route: ServerAlbumRoute
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        Screen(title: route.album.title) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkView(track: route.album.coverTrack(accountID: route.accountID), size: 132, radius: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.album.artist).font(Theme.body).foregroundStyle(Theme.text)
                    if !tracks.isEmpty {
                        Text("\(tracks.count) songs · \(formatTime(tracks.reduce(0) { $0 + $1.duration }))")
                            .font(Theme.caption).foregroundStyle(Theme.secondary)
                    }
                }
            }
            PlayButtons(tracks: tracks)
            LoadState(loading: loading, error: error) { Task { await load() } }
            TrackList(tracks: tracks) { $0.artist }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { if tracks.isEmpty { await load() } }
    }

    private func load() async {
        guard let client = servers.client(route.accountID) else { error = "This server isn't signed in."; loading = false; return }
        loading = true
        defer { loading = false }
        do {
            tracks = try await client.tracks(in: route.album)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct AddServerView: View {
    @EnvironmentObject private var servers: ServerStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var kind: ServerKind = .subsonic
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Picker("Server", selection: $kind) {
                    ForEach(ServerKind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("server-kind")
            } footer: {
                Text(kind.detail)
            }
            if kind == .plex {
                Section {
                    Button { signInToPlex() } label: {
                        Label("Sign in with Plex", systemImage: "person.crop.circle")
                    }
                    .disabled(working)
                } footer: {
                    Text("Opens Plex's sign-in page, then finds your server and the best way to reach it.")
                }
                Section("Or by address and token") {
                    field("Server address", text: $address, hint: "http://192.168.1.20:32400")
                    SecureField("Plex token", text: $password)
                }
            } else {
                Section {
                    field("Server address", text: $address, hint: kind == .subsonic ? "music.example.com" : "http://192.168.1.20:8096")
                    TextField("Username", text: $user)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                } footer: {
                    Text("Your password is kept in the iPhone's Keychain and sent only to this server.")
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(Theme.text) }
            }
            Section {
                Button { connect() } label: {
                    HStack {
                        Text(working ? "Connecting…" : "Connect").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working || address.isEmpty || (kind != .plex && user.isEmpty) || password.isEmpty)
                .accessibilityIdentifier("connect-server")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Add a server")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        TextField(title, text: text, prompt: Text(hint))
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(title)
            .accessibilityIdentifier("server-address")
    }

    private func connect() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                switch kind {
                case .subsonic: try await servers.addSubsonic(address: address, user: user, password: password)
                case .jellyfin: try await servers.addJellyfin(address: address, user: user, password: password)
                case .plex:
                    guard let url = normalizedServerURL(address) else { throw SourceError.badAddress }
                    try await servers.addPlex(name: url.host ?? "Plex", url: url, token: password)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func signInToPlex() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await servers.signInToPlex { url in
                    _ = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: "vesper")
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Radio

struct RadioView: View {
    @EnvironmentObject private var radio: RadioStore
    @EnvironmentObject private var player: Player
    @State private var query = ""
    @State private var results: [Station] = []
    @State private var searching = false
    @State private var searchError: String?

    var body: some View {
        Screen(title: "Radio") {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                if !radio.favourites.isEmpty {
                    SectionTitle(text: "Favourites")
                    stations(radio.favourites)
                }
                SectionTitle(text: "Popular")
                LoadState(loading: radio.popular.isEmpty && radio.loadError == nil, error: radio.loadError) {
                    Task { await radio.loadPopular() }
                }
                stations(radio.popular)
            } else {
                LoadState(loading: searching && results.isEmpty, error: searchError) {}
                if !searching && results.isEmpty && searchError == nil {
                    EmptyState(symbol: "questionmark", title: "No stations", message: "Nothing called “\(query)”.")
                }
                stations(results)
            }
        }
        .searchable(text: $query, prompt: "Station name")
        .task { await radio.loadPopular() }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { results = []; return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                results = try await radio.search(q)
                searchError = nil
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
        }
    }

    private func stations(_ list: [Station]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, station in
                HStack(spacing: 0) {
                    Button { player.play(list.map(\.track), startAt: i) } label: {
                        TrackRow(track: station.track, isCurrent: player.current?.id == station.track.id, subtitle: station.subtitle)
                    }
                    .buttonStyle(.plain)
                    Button { radio.toggleFavourite(station) } label: {
                        Image(systemName: radio.isFavourite(station) ? "star.fill" : "star")
                            .foregroundStyle(radio.isFavourite(station) ? Theme.sky : Theme.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(radio.isFavourite(station) ? "Remove \(station.name) from favourites" : "Add \(station.name) to favourites")
                }
            }
        }
    }
}

// MARK: - Podcasts

struct PodcastsView: View {
    @EnvironmentObject private var podcasts: PodcastStore
    @State private var query = ""
    @State private var results: [Podcast] = []
    @State private var searching = false
    @State private var searchError: String?

    var body: some View {
        Screen(title: "Podcasts") {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                if podcasts.subscriptions.isEmpty {
                    EmptyState(symbol: "mic", title: "No shows yet", message: "Search for a show and follow it to see new episodes here.")
                } else {
                    SectionTitle(text: "Following")
                    shows(podcasts.subscriptions)
                    let latest = podcasts.latest.map(\.track)
                    if !latest.isEmpty {
                        SectionTitle(text: "Latest episodes")
                        TrackList(tracks: Array(latest.prefix(15))) { $0.album }
                    }
                }
            } else {
                LoadState(loading: searching && results.isEmpty, error: searchError) {}
                shows(results)
            }
        }
        .searchable(text: $query, prompt: "Shows")
        .task { await podcasts.refreshAll() }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { results = []; return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                results = try await podcasts.search(q)
                searchError = nil
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
        }
    }

    private func shows(_ list: [Podcast]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(list) { p in
                NavigationLink(value: p) { PodcastRow(podcast: p) }.buttonStyle(.plain)
            }
        }
    }
}

struct PodcastRow: View {
    let podcast: Podcast

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(track: Track(id: "show:\(podcast.id)", title: podcast.title, artist: podcast.author, album: "", duration: 0,
                                     addedAt: Date(), hasArtwork: false, source: .podcast, artworkRef: podcast.artwork?.absoluteString),
                        size: 56, radius: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                Text(podcast.author).font(Theme.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
        }
        .frame(minHeight: 70)
        .contentShape(Rectangle())
    }
}

struct PodcastView: View {
    @EnvironmentObject private var podcasts: PodcastStore
    let podcast: Podcast
    @State private var loading = false
    @State private var error: String?

    private var episodes: [Episode] { podcasts.episodes[podcast.id] ?? [] }

    var body: some View {
        Screen(title: podcast.title) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkView(track: Track(id: "show:\(podcast.id)", title: podcast.title, artist: podcast.author, album: "", duration: 0,
                                         addedAt: Date(), hasArtwork: false, source: .podcast, artworkRef: podcast.artwork?.absoluteString),
                            size: 132, radius: 14)
                VStack(alignment: .leading, spacing: 10) {
                    Text(podcast.author).font(Theme.body).foregroundStyle(Theme.text).lineLimit(2)
                    Button { podcasts.toggleSubscription(podcast) } label: {
                        Text(podcasts.isSubscribed(podcast) ? "Following" : "Follow")
                            .font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 18).frame(height: 38)
                            .foregroundStyle(podcasts.isSubscribed(podcast) ? Theme.text : Theme.groundRGB.color)
                            .background(podcasts.isSubscribed(podcast) ? Theme.surfaceRaised : Theme.text, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            LoadState(loading: loading && episodes.isEmpty, error: episodes.isEmpty ? error : nil) { Task { await load() } }
            TrackList(tracks: episodes.map(\.track)) { track in
                let date = track.addedAt.formatted(date: .abbreviated, time: .omitted)
                return track.duration > 0 ? "\(date) · \(formatTime(track.duration))" : date
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            try await podcasts.refresh(podcast)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Downloads

struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        Screen(title: "Downloads") {
            if downloads.kept.isEmpty {
                EmptyState(symbol: "arrow.down.circle", title: "Nothing downloaded",
                           message: "Press and hold a server song or an episode, then choose Download.")
            } else {
                Text("These play without a connection.").font(Theme.caption).foregroundStyle(Theme.secondary)
                TrackList(tracks: downloads.kept)
            }
        }
    }
}
