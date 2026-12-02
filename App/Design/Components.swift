import SwiftUI

/// Covers from servers, stations and podcasts, fetched once and kept in memory.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private var tasks: [URL: Task<UIImage?, Never>] = [:]

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func image(for url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let task = tasks[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
            return UIImage(data: data)
        }
        tasks[url] = task
        let image = await task.value
        tasks[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

/// A song's cover, or a quiet navy square with a note (or a station or podcast sign) where it has none.
struct ArtworkView: View {
    @EnvironmentObject private var library: LibraryStore
    let track: Track?
    var size: CGFloat
    var radius: CGFloat = 10
    @State private var remote: UIImage?

    private var image: UIImage? {
        guard let track else { return nil }
        if let local = library.artwork(for: track) { return local }
        if let remote { return remote }
        return artworkURL(for: track).flatMap { ImageLoader.shared.cached($0) }
    }

    private var symbol: String {
        switch track?.source {
        case .radio: "dot.radiowaves.left.and.right"
        case .podcast: "mic.fill"
        default: "music.note"
        }
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Theme.midnight, Theme.navy.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.34, weight: .medium))
                        .foregroundStyle(Theme.text.opacity(0.75))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
        .task(id: track?.id) {
            remote = nil
            guard let track, !track.hasArtwork, let url = artworkURL(for: track) else { return }
            remote = await ImageLoader.shared.image(for: url)
        }
    }
}

/// A song in a list: cover, title, and who it is by.
struct TrackRow: View {
    let track: Track
    var isCurrent = false
    var subtitle: String?

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(track: track, size: 52, radius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isCurrent ? Theme.sky : Theme.text)
                    .lineLimit(1)
                // Spotify songs say so: they play in the Spotify app, without the Lab's effects.
                Text((track.source == .spotify ? "Spotify · " : "") + (subtitle ?? "\(track.artist) · \(track.album)"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(track.isLive ? "Live" : track.duration > 0 ? formatTime(track.duration) : "")
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(Theme.secondary)
        }
        .frame(minHeight: 64)
        .contentShape(Rectangle())
    }
}

/// Selected chip: white with dark text; the rest quiet.
struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 15)
                .frame(height: 36)
                .foregroundStyle(selected ? Theme.groundRGB.color : Theme.text)
                .background(selected ? Theme.text : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.heading).foregroundStyle(Theme.text)
    }
}
