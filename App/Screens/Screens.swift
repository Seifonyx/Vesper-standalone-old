import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: Player

    var body: some View {
        Screen(title: "Home") {
            if library.tracks.isEmpty {
                EmptyState(symbol: "music.note", title: "Nothing here yet",
                           message: "Add songs in Library and what you play shows up here.")
            } else {
                let recent = Array(library.recentlyPlayed.prefix(12))
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(text: "Jump back in")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(Array(recent.enumerated()), id: \.element.id) { i, track in
                                    Button { player.play(recent, startAt: i) } label: {
                                        VStack(alignment: .leading, spacing: 8) {
                                            ArtworkView(track: track, size: 148, radius: 14)
                                            Text(track.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                            Text(track.artist).font(Theme.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                                        }
                                        .frame(width: 148, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(track.title) by \(track.artist)")
                                }
                            }
                        }
                        .scrollClipDisabled()
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle(text: "Recently added").padding(.bottom, 6)
                    let added = Array(library.recentlyAdded.prefix(8))
                    ForEach(Array(added.enumerated()), id: \.element.id) { i, track in
                        Button { player.play(added, startAt: i) } label: {
                            TrackRow(track: track, isCurrent: player.current?.id == track.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct LibraryView: View {
    enum Kind: String, CaseIterable { case songs = "Songs", albums = "Albums", artists = "Artists" }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: Player
    @State private var kind: Kind = .songs
    @State private var picking = false

    var body: some View {
        Screen(title: "Library") {
            HStack(spacing: 8) {
                ForEach(Kind.allCases, id: \.self) { k in
                    Chip(title: k.rawValue, selected: k == kind) { kind = k }
                }
            }
            if library.tracks.isEmpty {
                VStack(spacing: 16) {
                    EmptyState(symbol: "square.and.arrow.down", title: "Your library is empty",
                               message: "Add songs from the Files app, or put them in On My iPhone › Alcyone › Music.")
                    Button { picking = true } label: {
                        Text("Add songs").font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.groundRGB.color)
                            .padding(.horizontal, 24).frame(height: 48)
                            .background(Theme.text, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
            } else {
                switch kind {
                case .songs: songs
                case .albums: albums
                case .artists: artists
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { picking = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add songs")
            }
        }
        .overlay {
            if library.isImporting {
                ProgressView("Adding songs…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await library.importFiles(urls) }
        }
        .navigationDestination(for: Album.self) { AlbumView(album: $0) }
        .navigationDestination(for: Artist.self) { ArtistView(artist: $0) }
    }

    private var songs: some View {
        let list = library.songs
        return LazyVStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, track in
                Button { player.play(list, startAt: i) } label: {
                    TrackRow(track: track, isCurrent: player.current?.id == track.id)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) { library.remove(track) } label: { Label("Remove from library", systemImage: "trash") }
                }
            }
        }
    }

    private var albums: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
            ForEach(library.albums) { album in
                NavigationLink(value: album) {
                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { g in ArtworkView(track: album.artworkTrack, size: g.size.width, radius: 12) }
                            .aspectRatio(1, contentMode: .fit)
                        Text(album.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(album.artist).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var artists: some View {
        LazyVStack(spacing: 0) {
            ForEach(library.artists) { artist in
                NavigationLink(value: artist) {
                    HStack(spacing: 14) {
                        ArtworkView(track: artist.tracks.first(where: \.hasArtwork) ?? artist.tracks.first, size: 52, radius: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(artist.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                            Text("\(artist.tracks.count) songs").font(Theme.caption).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                    }
                    .frame(minHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// An album's songs, with Play and Shuffle.
struct AlbumView: View {
    @EnvironmentObject private var player: Player
    let album: Album

    var body: some View {
        Screen(title: album.title) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkView(track: album.artworkTrack, size: 132, radius: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.artist).font(Theme.body).foregroundStyle(Theme.text)
                    Text("\(album.tracks.count) songs · \(formatTime(album.tracks.reduce(0) { $0 + $1.duration }))")
                        .font(Theme.caption).foregroundStyle(Theme.secondary)
                }
            }
            PlayButtons(tracks: album.tracks)
            ForEach(Array(album.tracks.enumerated()), id: \.element.id) { i, track in
                Button { player.play(album.tracks, startAt: i) } label: {
                    TrackRow(track: track, isCurrent: player.current?.id == track.id, subtitle: track.artist)
                }
                .buttonStyle(.plain)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ArtistView: View {
    @EnvironmentObject private var player: Player
    let artist: Artist

    var body: some View {
        Screen(title: artist.name) {
            PlayButtons(tracks: artist.tracks)
            ForEach(Array(artist.tracks.enumerated()), id: \.element.id) { i, track in
                Button { player.play(artist.tracks, startAt: i) } label: {
                    TrackRow(track: track, isCurrent: player.current?.id == track.id, subtitle: track.album)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct PlayButtons: View {
    @EnvironmentObject private var player: Player
    let tracks: [Track]

    var body: some View {
        HStack(spacing: 12) {
            button("Play", "play.fill", primary: true) { player.play(tracks, startAt: 0, shuffle: false) }
            button("Shuffle", "shuffle", primary: false) {
                player.play(tracks, startAt: Int.random(in: 0..<max(1, tracks.count)), shuffle: true)
            }
        }
    }

    private func button(_ title: String, _ symbol: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 46)
                .foregroundStyle(primary ? Theme.groundRGB.color : Theme.text)
                .background(primary ? Theme.text : Theme.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty)
    }
}

struct SearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: Player
    @State private var text = ""

    var body: some View {
        let found = library.search(text)
        Screen(title: "Search") {
            if text.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "Search your music",
                           message: "Songs, albums and artists in your library.")
            } else if found.isEmpty {
                EmptyState(symbol: "questionmark", title: "No matches", message: "Nothing in your library matches “\(text)”.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(found.enumerated()), id: \.element.id) { i, track in
                        Button { player.play(found, startAt: i) } label: { TrackRow(track: track, isCurrent: player.current?.id == track.id) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .searchable(text: $text, prompt: "Songs, albums, artists")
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
