import Foundation

struct Podcast: Codable, Identifiable, Hashable {
    var id: String { feedURL.absoluteString }
    let title: String
    let author: String
    let feedURL: URL
    let artwork: URL?
}

struct Episode: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let published: Date?
    let duration: TimeInterval
    let audioURL: URL
    let summary: String
    let podcastTitle: String
    let author: String
    let artwork: URL?

    var track: Track {
        Track(id: "podcast:\(id)", title: title, artist: author.isEmpty ? podcastTitle : author, album: podcastTitle,
              duration: duration, addedAt: published ?? Date(), hasArtwork: false, source: .podcast, remoteURL: audioURL,
              artworkRef: artwork?.absoluteString, format: audioURL.pathExtension.lowercased())
    }
}

/// Finds podcasts through Apple's public podcast search, which lists each show's own feed.
struct PodcastDirectory {
    var http = HTTP()

    private struct Results: Decodable { let results: [Item] }
    private struct Item: Decodable {
        let collectionName: String?
        let artistName: String?
        let feedUrl: String?
        let artworkUrl600: String?
        let artworkUrl100: String?
    }

    static func podcasts(from data: Data) throws -> [Podcast] {
        try JSONDecoder().decode(Results.self, from: data).results.compactMap { i in
            guard let feed = i.feedUrl.flatMap(URL.init(string:)), let title = i.collectionName else { return nil }
            return Podcast(title: title, author: i.artistName ?? "", feedURL: feed,
                           artwork: (i.artworkUrl600 ?? i.artworkUrl100).flatMap(URL.init(string:)))
        }
    }

    func search(_ text: String) async throws -> [Podcast] {
        let url = URL(string: "https://itunes.apple.com/search")!.with(["media": "podcast", "entity": "podcast", "limit": "25", "term": text])
        return try Self.podcasts(from: try await http.data(url))
    }
}

/// Reads a podcast's RSS feed: the show, and its episodes newest first.
final class FeedParser: NSObject, XMLParserDelegate {
    private(set) var title = ""
    private(set) var author = ""
    private(set) var artwork: URL?
    private(set) var episodes: [Episode] = []

    private var text = ""
    private var inItem = false
    private var inChannelImage = false
    private var item: [String: String] = [:]
    private var itemImage: URL?
    private var enclosure: URL?

    static func parse(_ data: Data, fallback: Podcast? = nil) -> (podcast: (title: String, author: String, artwork: URL?), episodes: [Episode]) {
        let p = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.shouldProcessNamespaces = false
        parser.parse()
        let title = p.title.isEmpty ? (fallback?.title ?? "Podcast") : p.title
        let author = p.author.isEmpty ? (fallback?.author ?? "") : p.author
        let artwork = p.artwork ?? fallback?.artwork
        let episodes = p.episodes.map {
            Episode(id: $0.id, title: $0.title, published: $0.published, duration: $0.duration, audioURL: $0.audioURL,
                    summary: $0.summary, podcastTitle: title, author: author, artwork: $0.artwork ?? artwork)
        }.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        return ((title, author, artwork), episodes)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item":
            inItem = true
            item = [:]
            itemImage = nil
            enclosure = nil
        case "enclosure" where inItem:
            if let u = attributes["url"].flatMap(URL.init(string:)), (attributes["type"] ?? "audio").hasPrefix("audio") || enclosure == nil {
                enclosure = u
            }
        case "itunes:image":
            let u = attributes["href"].flatMap(URL.init(string:))
            if inItem { itemImage = u } else if artwork == nil { artwork = u }
        case "image" where !inItem:
            inChannelImage = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(decoding: CDATABlock, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch name {
            case "item":
                inItem = false
                if let audio = enclosure {
                    episodes.append(Episode(id: item["guid"].flatMap { $0.isEmpty ? nil : $0 } ?? audio.absoluteString,
                                            title: item["title"] ?? "Episode", published: Self.date(item["pubDate"]),
                                            duration: Self.duration(item["itunes:duration"]), audioURL: audio,
                                            summary: Self.plain(item["itunes:summary"] ?? item["description"] ?? ""),
                                            podcastTitle: "", author: "", artwork: itemImage))
                }
            default:
                if item[name] == nil { item[name] = value }
            }
        } else {
            switch name {
            case "title" where !inChannelImage && title.isEmpty: title = value
            case "itunes:author" where author.isEmpty: author = value
            case "url" where inChannelImage && artwork == nil: artwork = URL(string: value)
            case "image": inChannelImage = false
            default: break
            }
        }
        text = ""
    }

    /// "1:02:03", "62:03" or "3723" → seconds.
    static func duration(_ text: String?) -> TimeInterval {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return 0 }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
                       "EEE, dd MMM yyyy HH:mm Z", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    /// Show notes come as HTML; the list shows plain text.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}

/// Shows you follow, and their episodes.
@MainActor
final class PodcastStore: ObservableObject {
    @Published private(set) var subscriptions: [Podcast] = []
    @Published private(set) var episodes: [String: [Episode]] = [:]

    var directory: PodcastDirectory
    private let http: HTTP
    private let defaults: UserDefaults
    private static let key = "podcasts.subscriptions"

    init(defaults: UserDefaults = .standard, http: HTTP = HTTP()) {
        self.defaults = defaults
        self.http = http
        directory = PodcastDirectory(http: http)
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([Podcast].self, from: data) {
            subscriptions = saved
        }
    }

    func isSubscribed(_ p: Podcast) -> Bool { subscriptions.contains { $0.id == p.id } }

    func toggleSubscription(_ p: Podcast) {
        if isSubscribed(p) {
            subscriptions.removeAll { $0.id == p.id }
        } else {
            subscriptions.append(p)
        }
        defaults.set(try? JSONEncoder().encode(subscriptions), forKey: Self.key)
    }

    @discardableResult
    func refresh(_ p: Podcast) async throws -> [Episode] {
        let data = try await http.data(p.feedURL)
        let list = FeedParser.parse(data, fallback: p).episodes
        episodes[p.id] = list
        return list
    }

    /// The newest episodes across every show you follow.
    var latest: [Episode] {
        subscriptions.flatMap { episodes[$0.id]?.prefix(5) ?? [] }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    func refreshAll() async {
        for p in subscriptions { _ = try? await refresh(p) }
    }

    func search(_ text: String) async throws -> [Podcast] { try await directory.search(text) }
}
