import Foundation

/// The servers you added, and a client for each. Accounts are in settings; passwords and tokens in the Keychain.
@MainActor
final class ServerStore: ObservableObject {
    /// The one the app uses, for making cover addresses where only a track is at hand.
    static var shared: ServerStore?

    @Published private(set) var accounts: [ServerAccount] = []

    private let defaults: UserDefaults
    let http: HTTP
    private static let key = "servers.accounts"

    init(defaults: UserDefaults = .standard, http: HTTP = HTTP()) {
        self.defaults = defaults
        self.http = http
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([ServerAccount].self, from: data) {
            accounts = saved
        }
    }

    func account(_ id: String?) -> ServerAccount? { accounts.first { $0.id == id } }

    func client(for account: ServerAccount) -> MusicServer? {
        guard let secret = Keychain.get(account.secretKey) else { return nil }
        switch account.kind {
        case .subsonic: return SubsonicServer(account: account, password: secret, http: http)
        case .jellyfin: return JellyfinServer(account: account, token: secret, http: http)
        case .plex: return PlexServer(account: account, token: secret, http: http)
        }
    }

    func client(_ id: String?) -> MusicServer? { account(id).flatMap(client(for:)) }

    func streamURL(for track: Track) -> URL? { client(track.accountID)?.streamURL(for: track) }

    func artworkURL(for track: Track, size: Int = 600) -> URL? {
        guard let ref = track.artworkRef else { return nil }
        return client(track.accountID)?.artworkURL(for: ref, size: size)
    }

    // MARK: Adding

    /// Checks the details work before keeping them.
    @discardableResult
    func addSubsonic(address: String, user: String, password: String) async throws -> ServerAccount {
        guard let url = normalizedServerURL(address) else { throw SourceError.badAddress }
        let account = ServerAccount(id: UUID().uuidString, kind: .subsonic, name: url.host ?? "Navidrome", url: url, user: user)
        try await SubsonicServer(account: account, password: password, http: http).check()
        keep(account, secret: password)
        return account
    }

    @discardableResult
    func addJellyfin(address: String, user: String, password: String) async throws -> ServerAccount {
        guard let url = normalizedServerURL(address) else { throw SourceError.badAddress }
        let signIn = try await JellyfinServer.signIn(url: url, user: user, password: password, http: http)
        let account = ServerAccount(id: UUID().uuidString, kind: .jellyfin, name: url.host ?? "Jellyfin", url: url, user: user,
                                    userID: signIn.User.Id)
        keep(account, secret: signIn.AccessToken)
        return account
    }

    @discardableResult
    func addPlex(name: String, url: URL, token: String) async throws -> ServerAccount {
        let account = ServerAccount(id: UUID().uuidString, kind: .plex, name: name, url: url, user: name)
        try await PlexServer(account: account, token: token, http: http).check()
        keep(account, secret: token)
        return account
    }

    /// Plex's own sign-in: `approve` shows Plex's page; afterwards Vesper asks plex.tv for the token and your server.
    @discardableResult
    func signInToPlex(approve: (URL) async throws -> Void) async throws -> ServerAccount {
        let pin = try await PlexServer.createPin(http: http)
        // Closing the page without it sending you back is fine: the pin says whether you approved.
        try? await approve(PlexServer.authURL(for: pin))
        var token: String?
        for _ in 0..<10 {
            token = try await PlexServer.checkPin(pin, http: http)
            if token != nil { break }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard let token else { throw SourceError.message("Plex sign-in wasn't finished.") }
        let server = try await PlexServer.findServer(userToken: token, http: http)
        return try await addPlex(name: server.name, url: server.url, token: server.token)
    }

    func remove(_ account: ServerAccount) {
        Keychain.set(nil, for: account.secretKey)
        accounts.removeAll { $0.id == account.id }
        save()
    }

    func rename(_ account: ServerAccount, to name: String) {
        guard let i = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        accounts[i].name = trimmed
        save()
    }

    private func keep(_ account: ServerAccount, secret: String) {
        Keychain.set(secret, for: account.secretKey)
        accounts.append(account)
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(accounts), forKey: Self.key)
    }
}
