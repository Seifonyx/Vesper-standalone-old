import AuthenticationServices
import SwiftUI

/// Spotify: connecting once (with your own Client ID), then Liked Songs and your playlists.
struct SpotifyView: View {
    @EnvironmentObject private var spotify: SpotifyStore
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var working = false
    @State private var error: String?
    @State private var confirmSignOut = false

    var body: some View {
        Screen(title: "Spotify") {
            if spotify.isSignedIn {
                signedIn
            } else {
                setup
            }
            if let error {
                Text(error).font(Theme.caption).foregroundStyle(Theme.text)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .toolbar {
            if spotify.isSignedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) { confirmSignOut = true } label: { Label("Disconnect Spotify", systemImage: "xmark.circle") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Spotify options")
                }
            }
        }
        .confirmationDialog("Disconnect Spotify?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { spotify.signOut() }
        } message: {
            Text("Your Spotify account isn't changed. Vesper forgets its sign-in.")
        }
        .task {
            if spotify.isSignedIn && spotify.userName == nil { await reload() }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("See your Liked Songs and playlists here, and play them through the Spotify app.")
                .font(Theme.body).foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Open developer.spotify.com/dashboard, sign in, and choose Create app.")
                step(2, "Give it any name. Under Redirect URIs add the address below, and tick Web API.")
                HStack {
                    Text(SpotifyStore.redirectURI).font(.system(size: 14, design: .monospaced)).foregroundStyle(Theme.sky)
                    Spacer()
                    Button("Copy") { UIPasteboard.general.string = SpotifyStore.redirectURI }
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                }
                .padding(12)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                step(3, "Save, open the app's settings, and copy its Client ID here.")
            }
            TextField("Client ID", text: $spotify.clientID)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(size: 15, design: .monospaced))
                .padding(14)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("spotify-client-id")
            Button { connect() } label: {
                HStack {
                    if working { ProgressView().tint(Theme.groundRGB.color) }
                    Text(working ? "Connecting…" : "Connect Spotify").font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity).frame(height: 48)
                .foregroundStyle(Theme.groundRGB.color)
                .background(Theme.text, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(working || spotify.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(spotify.clientID.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
            .accessibilityIdentifier("spotify-connect")
            Text("Playing Spotify songs needs Spotify Premium. Spotify plays its own sound, so the Audio Lab's effects don't reach Spotify songs.")
                .font(Theme.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.groundRGB.color)
                .frame(width: 22, height: 22).background(Theme.sky, in: Circle())
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.text)
        }
    }

    @ViewBuilder private var signedIn: some View {
        if let name = spotify.userName {
            Text(spotify.isPremium ? "Connected as \(name)" : "Connected as \(name). Without Premium, Spotify won't let other apps start songs.")
                .font(Theme.caption).foregroundStyle(Theme.secondary)
        }
        if working && spotify.playlists.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
        }
        SpotifyLists()
    }

    private func connect() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await spotify.signIn { url in
                    try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: "vesper")
                }
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func reload() async {
        working = true
        defer { working = false }
        do {
            try await spotify.loadLibrary()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Liked Songs and playlists as rows that open each list.
struct SpotifyLists: View {
    @EnvironmentObject private var spotify: SpotifyStore

    var body: some View {
        LazyVStack(spacing: 0) {
            NavigationLink(value: SpotifyList.liked) {
                row(title: "Liked Songs", subtitle: spotify.liked.isEmpty ? "Spotify" : "\(spotify.liked.count)+ songs · Spotify",
                    image: nil, symbol: "heart.fill")
            }
            .buttonStyle(.plain)
            ForEach(spotify.playlists) { p in
                NavigationLink(value: SpotifyList.playlist(p)) {
                    row(title: p.name, subtitle: [p.owner, "\(p.count) songs"].filter { !$0.isEmpty }.joined(separator: " · "),
                        image: p.image, symbol: "music.note.list")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func row(title: String, subtitle: String, image: URL?, symbol: String) -> some View {
        HStack(spacing: 14) {
            ArtworkView(track: Track(id: "list:\(title)", title: title, artist: "", album: "", duration: 0, addedAt: Date(),
                                     hasArtwork: false, source: .spotify, artworkRef: image?.absoluteString),
                        size: 52, radius: 8)
                .overlay {
                    if image == nil {
                        Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(subtitle).font(Theme.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
        }
        .frame(minHeight: 64)
        .contentShape(Rectangle())
    }
}

struct SpotifyListView: View {
    @EnvironmentObject private var spotify: SpotifyStore
    let list: SpotifyList
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        Screen(title: list.title) {
            Text("Plays in the Spotify app. Audio Lab effects don't reach Spotify songs.")
                .font(Theme.caption).foregroundStyle(Theme.secondary)
            PlayButtons(tracks: tracks)
            LoadState(loading: loading, error: error) { Task { await load() } }
            TrackList(tracks: tracks)
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { if tracks.isEmpty { await load() } }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            tracks = try await spotify.tracks(of: list)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
