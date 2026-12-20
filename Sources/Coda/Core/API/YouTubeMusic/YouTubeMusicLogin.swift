import Foundation

/// Browser-free Cookie sign-in for YouTube Music.
/// ZERO WebKit: parses a pasted Cookie header (or JSON cookie export) from Chrome/Safari DevTools,
/// verifies via InnerTube (`account/account_menu` + `account/accounts_list` + `browse("FEmusic_liked_playlists")`),
/// and returns verified Keychain-compatible credentials.
@MainActor
final class YouTubeMusicLogin: PlatformQRLogin {
    private let client: YouTubeMusicClient
    private var activeTask: Task<Confirmed, Error>?

    init(client: YouTubeMusicClient) {
        self.client = client
        super.init()
        self.method = .web
    }

    override var methods: [Method] { [.web] }

    override var cookieHelpURL: URL? {
        URL(string: "https://music.youtube.com/")
    }

    override func signInOnWeb() async throws -> Confirmed {
        cancelForm()
        let rawInput = cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawInput.isEmpty else {
            throw ProviderRequestError.unknown(
                providerLocalized(
                    "请先在浏览器打开 music.youtube.com 并登录，从开发者工具复制请求头中的 Cookie 并粘贴到此处。",
                    "Sign in at music.youtube.com in your browser, copy the Cookie header from DevTools, and paste it here."
                )
            )
        }
        guard var credentials = YouTubeMusicSession.credentials(fromCookieInput: rawInput),
              let session = YouTubeMusicSession.parse(credentials: credentials) else {
            throw ProviderRequestError.unknown(
                providerLocalized(
                    "未检测到有效的 YouTube Music 登录 Cookie（需要包含 SAPISID/SID 或 __Secure-3PAPISID/__Secure-3PSID）。",
                    "Missing required YouTube Music auth cookies (SAPISID/SID or __Secure-3PAPISID/__Secure-3PSID)."
                )
            )
        }

        let client = self.client
        let task = Task<Confirmed, Error> {
            let (profile, _, visitor) = try await client.verifyIdentity(initial: true, overrideSession: session)
            try Task.checkCancellation()
            credentials["userid"] = profile.userID
            if let visitor, !visitor.isEmpty {
                credentials["visitor"] = visitor
            }
            return Confirmed(credentials: credentials, nickname: profile.nickname)
        }
        activeTask = task
        defer { activeTask = nil }
        return try await task.value
    }

    override func cancelForm() {
        activeTask?.cancel()
        activeTask = nil
    }

    override func cancel() {
        cancelForm()
    }
}
