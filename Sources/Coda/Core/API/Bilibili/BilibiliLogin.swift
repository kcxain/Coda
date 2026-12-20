import Foundation

/// Pure-native Bilibili App QR code login (zero WebKit).
/// Uses `/x/passport-login/web/qrcode/generate` + `/x/passport-login/web/qrcode/poll`.
@MainActor
final class BilibiliQRLogin: PlatformQRLogin {
    private let client: BilibiliClient
    private var pendingKey: String?

    init(client: BilibiliClient) {
        self.client = client
        super.init()
        self.channel = Self.bilibiliChannel
    }

    private static let bilibiliChannel = Channel(id: "bilibili", name: "哔哩哔哩")

    override var methods: [Method] { [.qr] }
    override var channels: [Channel] { [Self.bilibiliChannel] }
    override var prompt: String { String(localized: "用哔哩哔哩客户端扫码登录") }
    override var singleDeviceHint: String? { Self.singleDeviceHint(app: "哔哩哔哩") }
    override var hasPendingCode: Bool { pendingKey != nil }

    override func discardPendingCode() {
        pendingKey = nil
    }

    override func cancel() {
        pendingKey = nil
    }

    override func run() async throws -> Confirmed? {
        let key: String
        if let existing = pendingKey {
            key = existing
        } else {
            beginNewCode()
            let qr = try await client.generateQR()
            try Task.checkCancellation()
            guard let qrImage = Self.qrImage(qr.url) else {
                status = String(localized: "二维码生成失败，请刷新")
                return nil
            }
            pendingKey = qr.key
            image = qrImage
            status = String(localized: "等待扫码")
            key = qr.key
        }

        return try await poll(confirmingIn: "哔哩哔哩") { [weak self] in
            guard let self, self.pendingKey == key else { return .expired }
            let result = try await self.client.pollQR(key: key)
            switch result {
            case .waiting:
                return .waiting
            case .scanned:
                return .scanned
            case .expired:
                return .expired
            case .error(let message):
                return .error(message)
            case .confirmed(let cookies, _):
                guard let sessdata = cookies["SESSDATA"], BilibiliValidators.safeCookie(sessdata),
                      let jct = cookies["bili_jct"], BilibiliValidators.hex32(jct) else {
                    return .error(String(localized: "未取得完整登录凭证，请重新扫码"))
                }
                do {
                    let inspected = try await self.client.inspectAccount(credentials: cookies)
                    var finalCredentials = cookies
                    finalCredentials["DedeUserID"] = inspected.profile.userID
                    finalCredentials["userid"] = inspected.profile.userID
                    return .success(Confirmed(credentials: finalCredentials, nickname: inspected.profile.nickname))
                } catch let error as BilibiliError {
                    return .error(error.localizedDescription)
                }
            }
        }
    }
}
