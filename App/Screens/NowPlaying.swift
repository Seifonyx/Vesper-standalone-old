import AVKit
import SwiftUI

/// The bar above the tabs while something plays: cover, title, play/pause. Tapping it opens Now Playing.
struct MiniPlayerBar: View {
    @EnvironmentObject private var player: Player
    let open: () -> Void

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        ArtworkView(track: track, size: 40, radius: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(track.artist).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mini-player")
                .accessibilityLabel("Now playing: \(track.title) by \(track.artist)")
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("mini-play")
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
        }
    }
}

/// The full player.
struct NowPlayingView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var lab: AudioLab
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing: TimeInterval?
    @State private var drift = false
    @State private var showingLab = false

    var body: some View {
        ZStack {
            aura
            VStack(spacing: 20) {
                header
                Spacer(minLength: 4)
                ArtworkView(track: player.current, size: 300, radius: 20)
                    .shadow(color: .black.opacity(0.55), radius: 24, y: 18)
                    .scaleEffect(player.isPlaying ? 1 : 0.9)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: player.isPlaying)
                Spacer(minLength: 4)
                titles
                scrubber
                controls
                bottomRow
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .preferredColorScheme(.dark)
    }

    /// Slow navy light behind everything.
    private var aura: some View {
        ZStack {
            Theme.ground
            Circle().fill(RadialGradient(colors: [Theme.navy.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 230))
                .frame(width: 460, height: 460)
                .offset(x: drift ? -60 : -110, y: drift ? -230 : -280)
            Circle().fill(RadialGradient(colors: [Theme.midnight.opacity(0.8), .clear], center: .center, startRadius: 0, endRadius: 240))
                .frame(width: 480, height: 480)
                .offset(x: drift ? 120 : 170, y: drift ? 120 : 60)
            LinearGradient(colors: [.clear, Theme.ground.opacity(0.7)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { drift = true }
        }
        .accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close player")
            Spacer()
            VStack(spacing: 2) {
                Text(sourceName).font(.system(size: 15, weight: .semibold))
                Text(player.current?.album ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .foregroundStyle(Theme.text)
    }

    private var sourceName: String {
        guard let track = player.current else { return "" }
        switch track.source {
        case .file: return "Your library"
        case .server: return ServerStore.shared?.account(track.accountID)?.name ?? "Server"
        default: return track.source.label
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(player.liveTitle ?? player.current?.title ?? "")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .accessibilityIdentifier("now-title")
            Text(player.liveTitle != nil ? player.current?.title ?? "" : player.current?.artist ?? "")
                .font(.system(size: 16))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shownPosition: TimeInterval { scrubbing ?? player.position }

    @ViewBuilder private var scrubber: some View {
        if player.current?.isLive == true {
            HStack(spacing: 10) {
                Text("LIVE").font(.system(size: 12, weight: .bold)).tracking(0.5)
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Theme.navy, in: Capsule())
                    .foregroundStyle(Theme.text)
                Text(player.isPlaying ? "Listening for \(formatTime(player.position))" : "Paused")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("elapsed")
                Spacer()
            }
            .frame(height: 64)
        } else {
            fileScrubber
        }
    }

    private var fileScrubber: some View {
        VStack(spacing: 6) {
            WaveScrubber(fraction: player.duration > 0 ? shownPosition / player.duration : 0, seed: player.current?.id ?? "") { f, done in
                let t = f * player.duration
                if done {
                    player.seek(to: t)
                    scrubbing = nil
                } else {
                    scrubbing = t
                }
            }
            .frame(height: 44)
            .accessibilityElement()
            .accessibilityLabel("Song position")
            .accessibilityValue("\(formatTime(shownPosition)) of \(formatTime(player.duration))")
            .accessibilityAdjustableAction { dir in
                player.seek(to: max(0, min(player.duration, player.position + (dir == .increment ? 10 : -10))))
            }
            HStack {
                Text(formatTime(shownPosition)).accessibilityIdentifier("elapsed")
                Spacer()
                Text("-" + formatTime(max(0, player.duration - shownPosition)))
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(Theme.secondary)
        }
    }

    private var controls: some View {
        HStack {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.system(size: 20)).frame(width: 44, height: 44)
            }
            .foregroundStyle(player.queue.shuffled ? Theme.sky : Theme.secondary)
            .accessibilityLabel("Shuffle")
            .accessibilityValue(player.queue.shuffled ? "On" : "Off")
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 56, height: 56)
            }
            .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlay() } label: {
                ZStack {
                    if player.isLoading {
                        ProgressView().tint(Theme.groundRGB.color)
                    } else {
                        Image(systemName: player.isPlaying ? (player.isLive ? "stop.fill" : "pause.fill") : "play.fill")
                            .font(.system(size: 30))
                    }
                }
                    .foregroundStyle(Theme.groundRGB.color)
                    .frame(width: 76, height: 76)
                    .background(Color.white, in: Circle())
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 8)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("play-pause")
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 56, height: 56)
            }
            .accessibilityLabel("Next")
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.queue.repeatMode == .one ? "repeat.1" : "repeat").font(.system(size: 20)).frame(width: 44, height: 44)
            }
            .foregroundStyle(player.queue.repeatMode == .off ? Theme.secondary : Theme.sky)
            .accessibilityLabel("Repeat")
            .accessibilityValue(player.queue.repeatMode.rawValue)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
    }

    private var bottomRow: some View {
        VStack(spacing: 12) {
            Button { showingLab = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.sky)
                    Text(lab.summary).font(.system(size: 14, weight: .medium)).monospacedDigit()
                }
                .padding(.horizontal, 16).frame(height: 40)
                .foregroundStyle(Theme.text)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("effects-chip")
            .accessibilityLabel("Audio Lab: \(lab.summary)")
            HStack {
                if let error = player.lastError {
                    Text(error).font(Theme.caption).foregroundStyle(Theme.secondary).lineLimit(2)
                }
                Spacer()
                RoutePicker().frame(width: 44, height: 44).accessibilityLabel("Play on another device")
            }
        }
        .sheet(isPresented: $showingLab) {
            NavigationStack {
                LabView()
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showingLab = false } } }
            }
            .environmentObject(lab).environmentObject(player).environmentObject(library)
            .presentationDetents([.large])
            .presentationBackground(Theme.ground)
        }
    }
}

/// Bars that fill as the song plays, and seek where they are dragged or tapped.
struct WaveScrubber: View {
    let fraction: Double
    let seed: String
    let onChange: (Double, Bool) -> Void

    private var heights: [Double] {
        var h = UInt64(5381)
        for b in seed.utf8 { h = (h &* 33) &+ UInt64(b) }
        return (0..<52).map { i in
            let x = Double(i)
            let wobble = Double((h >> UInt64(i % 40)) & 0x7) / 14
            return 0.3 + 0.7 * min(1, abs(sin(x * 0.61) * 0.6 + sin(x * 0.23 + 1) * 0.4) + wobble * 0.3)
        }
    }

    var body: some View {
        GeometryReader { g in
            let hs = heights
            HStack(alignment: .center, spacing: 3) {
                ForEach(hs.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Double(i) / Double(hs.count) < fraction ? Color.white : Color.white.opacity(0.26))
                        .frame(height: 8 + hs[i] * 34)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(min(1, max(0, $0.location.x / g.size.width)), false) }
                .onEnded { onChange(min(1, max(0, $0.location.x / g.size.width)), true) })
        }
    }
}

/// AirPlay and Bluetooth: the system's own picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor(white: 0.95, alpha: 0.7)
        v.activeTintColor = UIColor(red: 0.66, green: 0.75, blue: 0.94, alpha: 1)
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
