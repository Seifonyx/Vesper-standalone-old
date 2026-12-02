import SwiftUI

/// A song's cover, or a quiet navy square with a note where it has none.
struct ArtworkView: View {
    @EnvironmentObject private var library: LibraryStore
    let track: Track?
    var size: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        Group {
            if let track, let image = library.artwork(for: track) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Theme.midnight, Theme.navy.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.34, weight: .medium))
                        .foregroundStyle(Theme.text.opacity(0.75))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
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
                Text(subtitle ?? "\(track.artist) · \(track.album)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(formatTime(track.duration))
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
