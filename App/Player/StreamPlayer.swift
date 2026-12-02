import AVFoundation

/// The system player, for what the engine can't take: HLS radio, and songs while they are still downloading.
/// No effects reach it.
@MainActor
final class StreamPlayer {
    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    var onEnd: (() -> Void)?
    var onFail: ((String) -> Void)?
    private var statusObservation: NSKeyValueObservation?

    func load(_ url: URL, at seconds: TimeInterval = 0) {
        stop()
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        if seconds > 0 { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.onEnd?() }
        }
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let text = item.error?.localizedDescription ?? "It couldn't be played."
            Task { @MainActor in self?.onFail?(text) }
        }
        self.player = player
    }

    func play() { player?.play() }
    func pause() { player?.pause() }

    func stop() {
        player?.pause()
        player = nil
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    func seek(to seconds: TimeInterval) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    var currentTime: TimeInterval {
        let t = player?.currentTime().seconds ?? 0
        return t.isFinite ? t : 0
    }

    var duration: TimeInterval {
        let d = player?.currentItem?.duration.seconds ?? 0
        return d.isFinite ? d : 0
    }

    var isActive: Bool { player != nil }
}
