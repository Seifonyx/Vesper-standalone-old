import Foundation

enum RepeatMode: String, Codable, CaseIterable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// What plays next: the songs in their order (shuffled or not), where we are, and what happens at the end.
/// Plain values only, so it is tested on its own (Tests/PlayQueueTests.swift).
struct PlayQueue: Equatable {
    private(set) var original: [Track] = []
    private(set) var order: [Track] = []
    private(set) var index: Int?
    private(set) var shuffled = false
    var repeatMode: RepeatMode = .off

    var current: Track? { index.map { order[$0] } }
    var upNext: [Track] { index.map { Array(order[($0 + 1)...]) } ?? [] }
    var isEmpty: Bool { order.isEmpty }

    /// Starts `tracks` at `start`. With shuffle on, the chosen song plays first and the rest follow in a random order.
    mutating func start(_ tracks: [Track], at start: Int, shuffle: Bool? = nil, using rng: inout some RandomNumberGenerator) {
        guard tracks.indices.contains(start) else { return }
        original = tracks
        if let shuffle { shuffled = shuffle }
        if shuffled {
            var rest = tracks
            let first = rest.remove(at: start)
            rest.shuffle(using: &rng)
            order = [first] + rest
            index = 0
        } else {
            order = tracks
            index = start
        }
    }

    mutating func start(_ tracks: [Track], at start: Int, shuffle: Bool? = nil) {
        var rng = SystemRandomNumberGenerator()
        self.start(tracks, at: start, shuffle: shuffle, using: &rng)
    }

    /// Shuffle on or off, keeping the song that plays.
    mutating func setShuffle(_ on: Bool, using rng: inout some RandomNumberGenerator) {
        guard on != shuffled else { return }
        shuffled = on
        guard let now = current else { return }
        if on {
            var rest = original.filter { $0.id != now.id }
            rest.shuffle(using: &rng)
            order = [now] + rest
            index = 0
        } else {
            order = original
            index = original.firstIndex { $0.id == now.id } ?? 0
        }
    }

    mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    /// The song after this one when it ends by itself (repeat one plays it again), or nil at the end.
    mutating func advanceAfterEnd() -> Track? {
        if repeatMode == .one { return current }
        return skipForward()
    }

    /// The next song when the person skips: repeat one does not hold a skip back.
    @discardableResult
    mutating func skipForward() -> Track? {
        guard let i = index else { return nil }
        if i + 1 < order.count {
            index = i + 1
        } else if repeatMode != .off, !order.isEmpty {
            index = 0
        } else {
            return nil
        }
        return current
    }

    /// The song before this one (the first song stays where it is, unless repeat wraps round to the last).
    @discardableResult
    mutating func skipBack() -> Track? {
        guard let i = index else { return nil }
        if i > 0 {
            index = i - 1
        } else if repeatMode == .all, !order.isEmpty {
            index = order.count - 1
        }
        return current
    }

    mutating func jump(to position: Int) -> Track? {
        guard order.indices.contains(position) else { return nil }
        index = position
        return current
    }

    mutating func clear() {
        original = []; order = []; index = nil
    }
}
