import Foundation
import Security

/// A failed request, said the way a person can act on.
enum SourceError: LocalizedError, Equatable {
    case badAddress
    case status(Int)
    case message(String)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .badAddress: "That address doesn't look right."
        case .status(401), .status(403): "The server said the sign-in is wrong."
        case .status(404): "The server doesn't have that."
        case .status(let code): "The server answered with an error (\(code))."
        case .message(let text): text
        case .notSignedIn: "Sign in first."
        }
    }
}

/// Requests for every source. Tests give it a session that answers from canned data.
struct HTTP {
    var session: URLSession = .shared
    static let userAgent = "Vesper/1 (iOS music player)"

    func data(_ request: URLRequest) async throws -> Data {
        var request = request
        if request.value(forHTTPHeaderField: "User-Agent") == nil { request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SourceError.status(0) }
        guard (200..<300).contains(http.statusCode) else { throw SourceError.status(http.statusCode) }
        return data
    }

    func data(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return try await data(request)
    }

    func json<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(request))
    }

    func json<T: Decodable>(_ type: T.Type, _ url: URL, headers: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(url, headers: headers))
    }
}

/// "demo.navidrome.org" → "https://demo.navidrome.org"; trailing slashes go.
func normalizedServerURL(_ text: String) -> URL? {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") { t = "https://" + t }
    while t.hasSuffix("/") { t.removeLast() }
    guard let url = URL(string: t), url.host != nil else { return nil }
    return url
}

extension URL {
    /// Appends a path that may already start with a slash, keeping any path the server address has.
    func adding(path: String) -> URL {
        var base = absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + (path.hasPrefix("/") ? path : "/" + path)) ?? self
    }

    func with(_ items: [String: String]) -> URL {
        guard var c = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        c.queryItems = (c.queryItems ?? []) + items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // "+" stays literal in queries unless encoded, and servers read it as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url ?? self
    }
}

/// Passwords and tokens: in the Keychain, never in files or settings.
enum Keychain {
    private static let service = "app.vesper.player"

    static func set(_ value: String?, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard let value else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
