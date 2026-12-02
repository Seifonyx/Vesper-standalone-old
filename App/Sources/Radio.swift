import Foundation

/// An internet radio station, from the free Radio Browser directory (radio-browser.info).
struct Station: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let favicon: URL?
    let tags: String
    let country: String
    let codec: String
    let bitrate: Int
    let hls: Bool

    var subtitle: String {
        let firstTags = tags.split(separator: ",").prefix(2).map { $0.trimmingCharacters(in: .whitespaces).capitalized }
        return ([country] + firstTags).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var track: Track {
        Track(id: "radio:\(id)", title: name, artist: subtitle.isEmpty ? "Radio" : subtitle, album: "Radio", duration: 0,
              addedAt: Date(), hasArtwork: false, source: .radio, remoteURL: url, artworkRef: favicon?.absoluteString,
              format: hls ? "hls" : codec.lowercased())
    }
}

/// Searches Radio Browser. Its servers come and go, so a few are tried in turn.
struct RadioDirectory {
    var http = HTTP()
    var hosts = ["all.api.radio-browser.info", "de1.api.radio-browser.info", "de2.api.radio-browser.info",
                 "fi1.api.radio-browser.info", "nl1.api.radio-browser.info"]

    private struct Item: Decodable {
        let stationuuid: String
        let name: String?
        let url_resolved: String?
        let url: String?
        let favicon: String?
        let tags: String?
        let country: String?
        let codec: String?
        let bitrate: Int?
        let hls: Int?
    }

    static func stations(from data: Data) throws -> [Station] {
        try JSONDecoder().decode([Item].self, from: data).compactMap { i in
            guard let address = i.url_resolved.flatMap({ $0.isEmpty ? nil : $0 }) ?? i.url, let url = URL(string: address),
                  let name = i.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            let codec = (i.codec ?? "").uppercased()
            // The engine decodes MP3 and AAC; HLS plays through the system player; other codecs are left out.
            let playable = codec.isEmpty || codec == "UNKNOWN" || codec.contains("MP3") || codec.contains("AAC") || i.hls == 1
            guard playable else { return nil }
            return Station(id: i.stationuuid, name: name, url: url,
                           favicon: i.favicon.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil },
                           tags: i.tags ?? "", country: i.country ?? "", codec: codec, bitrate: i.bitrate ?? 0, hls: i.hls == 1)
        }
    }

    private func get(_ path: String, _ params: [String: String]) async throws -> [Station] {
        var lastError: Error = SourceError.message("Radio Browser couldn't be reached.")
        for host in hosts {
            guard let base = URL(string: "https://\(host)/json/\(path)") else { continue }
            do {
                return try Self.stations(from: try await http.data(base.with(params)))
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func search(_ text: String, limit: Int = 40) async throws -> [Station] {
        try await get("stations/search", ["name": text, "limit": "\(limit)", "hidebroken": "true", "order": "clickcount", "reverse": "true"])
    }

    func popular(limit: Int = 40) async throws -> [Station] {
        try await get("stations/search", ["limit": "\(limit)", "hidebroken": "true", "order": "clickcount", "reverse": "true"])
    }
}

/// Your favourite stations, and the popular list.
@MainActor
final class RadioStore: ObservableObject {
    @Published private(set) var favourites: [Station] = []
    @Published private(set) var popular: [Station] = []
    @Published private(set) var loadError: String?

    var directory: RadioDirectory
    private let defaults: UserDefaults
    private static let key = "radio.favourites"

    init(defaults: UserDefaults = .standard, directory: RadioDirectory = RadioDirectory()) {
        self.defaults = defaults
        self.directory = directory
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([Station].self, from: data) {
            favourites = saved
        }
    }

    func isFavourite(_ station: Station) -> Bool { favourites.contains { $0.id == station.id } }

    func toggleFavourite(_ station: Station) {
        if isFavourite(station) {
            favourites.removeAll { $0.id == station.id }
        } else {
            favourites.append(station)
        }
        defaults.set(try? JSONEncoder().encode(favourites), forKey: Self.key)
    }

    func loadPopular() async {
        guard popular.isEmpty else { return }
        do {
            popular = try await directory.popular()
            loadError = nil
        } catch {
            loadError = "Couldn't load stations: \(error.localizedDescription)"
        }
    }

    func search(_ text: String) async throws -> [Station] { try await directory.search(text) }
}
