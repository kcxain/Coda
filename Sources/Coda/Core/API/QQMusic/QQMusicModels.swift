import Foundation

// MARK: - Constants

enum QQMusicConstants {
    static let musicuURL = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    static let webMusicuURL = "https://u6.y.qq.com/cgi-bin/musics.fcg"
    static let searchBaseURL = "https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp"
    static let likedPlaylistID = -201
    static let likedCoverURL = "https://y.gtimg.cn/mediastyle/global/img/cover_like.png"

    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 QQMusic/9.0.5"
    static let musicuUA = "Mozilla/5.0 (compatible; MSIE 9.0; Windows NT 6.1; WOW64; Trident/5.0)"
    static let chromeUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    static let macChromeUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let firefoxUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0"
    static let androidAppUA = "QQMusic 14090008(android 10)"

    static let qimeiRSADERBase64 = "MIGJAoGBAMQjGDCi61/CgnFwZB552A/sUb2poi5LSrN9HyBaSuRNkozaJYefZqNCkFFmMxKhJ/r4oka9qvY5GEF+kNfJW1kIqmotD4UuSmdwKUpUisHC/o8fJS+4JvSshquaAOfOR9ACpW58S1HriJrMYMpq28n3LoH00xsd10ZIBSZFMKsdAgMBAAE="
    static let webGCMKey: [UInt8] = [189, 48, 95, 16, 208, 255, 116, 182, 239, 84, 218, 184, 53, 181, 225, 207]
    static let webRespMask: [UInt8] = [122, 63, 140, 29, 94, 155, 47, 10, 108, 77, 126, 139, 31, 58, 92, 157, 14, 43, 111, 74, 129]
    static let webSignMask: [UInt8] = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179]

    static let expiredCodes: Set<Int> = [1000, 4000, 104400, 104401]
    static let renewalLeadSeconds: TimeInterval = 6 * 60 * 60
    static let playbackRenewalInterval: TimeInterval = 10 * 60
    static let renewalRetryDelay: TimeInterval = 5 * 60

    static let tiers: [AudioQuality] = [.standard, .higher, .exhigh, .lossless, .hires, .jyeffect, .sky, .jymaster]
    static let offeredTiers: [AudioQuality] = [.standard, .exhigh, .lossless, .hires, .jyeffect, .sky, .jymaster]

    static func tierDisplayName(_ quality: AudioQuality) -> String {
        switch quality {
        case .standard: return "标准"
        case .higher: return "较高"
        case .exhigh: return "极高"
        case .lossless: return "无损"
        case .hires: return "Hi-Res"
        case .jyeffect: return "高清臻音（臻品音质）"
        case .sky: return "全景声（臻品全景声）"
        case .jymaster: return "母带（臻品母带）"
        }
    }

    static let commentEmojis: [String: String] = [
        "e400846": "😘", "e400874": "😴", "e400825": "😃", "e400847": "😙", "e400835": "😍", "e400873": "😳", "e400836": "😎", "e400867": "😭",
        "e400832": "😊", "e400837": "😏", "e400875": "😫", "e400831": "😉", "e400855": "😡", "e400823": "😄", "e400862": "😨", "e400844": "😖",
        "e400841": "😓", "e400830": "😈", "e400828": "😆", "e400833": "😋", "e400822": "😀", "e400843": "😕", "e400829": "😇", "e400824": "😂",
        "e400834": "😌", "e400877": "😷", "e400132": "🍉", "e400181": "🍺", "e401067": "☕️", "e400186": "🥧", "e400343": "🐷", "e400116": "🌹",
        "e400126": "🍃", "e400613": "💋", "e401236": "❤️", "e400622": "💔", "e400637": "💣", "e400643": "💩", "e400773": "🔪", "e400102": "🌛",
        "e401328": "🌞", "e400420": "👏", "e400914": "🙌", "e400408": "👍", "e400414": "👎", "e401121": "✋", "e400396": "👋", "e400384": "👉",
        "e401115": "✊", "e400402": "👌", "e400905": "🙈", "e400906": "🙉", "e400907": "🙊", "e400562": "👻", "e400932": "🙏", "e400644": "💪",
        "e400611": "💉", "e400185": "🎁", "e400655": "💰", "e400325": "🐥", "e400612": "💊", "e400198": "🎉", "e401685": "⚡️", "e400631": "💝",
        "e400768": "🔥", "e400432": "👑",
    ]
}

// MARK: - Quality Specs

struct QQAudioBRSpec: Sendable {
    let prefix: String
    let ext: String
    let encrypted: Bool
    let sizeKey: String
    let tier: AudioQuality
    let nominalBitrate: Int

    static let all: [String: QQAudioBRSpec] = [
        "AIM0": .init(prefix: "AIM0", ext: "mflac", encrypted: true,  sizeKey: "size_master",   tier: .jymaster, nominalBitrate: 2_304_000),
        "AI00": .init(prefix: "AI00", ext: "flac",  encrypted: false, sizeKey: "size_master",   tier: .jymaster, nominalBitrate: 2_304_000),
        "Q0M0": .init(prefix: "Q0M0", ext: "mflac", encrypted: true,  sizeKey: "size_atmos_2",  tier: .sky,      nominalBitrate: 1_411_000),
        "Q000": .init(prefix: "Q000", ext: "flac",  encrypted: false, sizeKey: "size_atmos_2",  tier: .sky,      nominalBitrate: 1_411_000),
        "Q0M1": .init(prefix: "Q0M1", ext: "mflac", encrypted: true,  sizeKey: "size_atmos_51", tier: .jyeffect, nominalBitrate: 1_411_000),
        "Q001": .init(prefix: "Q001", ext: "flac",  encrypted: false, sizeKey: "size_atmos_51", tier: .jyeffect, nominalBitrate: 1_411_000),
        "RS01": .init(prefix: "RS01", ext: "flac",  encrypted: false, sizeKey: "size_hires",    tier: .hires,    nominalBitrate: 1_411_000),
        "RSM1": .init(prefix: "RS01", ext: "mflac", encrypted: true,  sizeKey: "size_hires",    tier: .hires,    nominalBitrate: 1_411_000),
        "F000": .init(prefix: "F000", ext: "flac",  encrypted: false, sizeKey: "size_flac",     tier: .lossless, nominalBitrate: 999_000),
        "F0M0": .init(prefix: "F0M0", ext: "mflac", encrypted: true,  sizeKey: "size_flac",     tier: .lossless, nominalBitrate: 999_000),
        "M800": .init(prefix: "M800", ext: "mp3",   encrypted: false, sizeKey: "size_320mp3",   tier: .exhigh,   nominalBitrate: 320_000),
        "M500": .init(prefix: "M500", ext: "mp3",   encrypted: false, sizeKey: "size_128mp3",   tier: .standard, nominalBitrate: 128_000),
        "C400": .init(prefix: "C400", ext: "m4a",   encrypted: false, sizeKey: "size_96aac",    tier: .standard, nominalBitrate: 96_000),
    ]

    static let tierSizeFields: [(AudioQuality, String)] = [
        (.standard, "size_128mp3"),
        (.exhigh, "size_320mp3"),
        (.lossless, "size_flac"),
        (.hires, "size_hires"),
        (.jyeffect, "size_atmos_51"),
        (.sky, "size_atmos_2"),
        (.jymaster, "size_master"),
    ]

    static func fallbackBRs(for quality: AudioQuality, loggedIn: Bool) -> [String] {
        var ladder: [String] = []
        func push(_ br: String) {
            guard !ladder.contains(br) else { return }
            if let spec = all[br], spec.encrypted, !loggedIn { return }
            ladder.append(br)
        }
        switch quality {
        case .jymaster:
            for br in ["AIM0", "AI00", "RS01", "RSM1", "F000", "F0M0", "M800", "M500", "C400"] { push(br) }
        case .sky:
            for br in ["Q0M0", "Q000", "Q0M1", "Q001", "RS01", "RSM1", "F000", "F0M0", "M800", "M500", "C400"] { push(br) }
        case .jyeffect:
            for br in ["Q0M1", "Q001", "RS01", "RSM1", "F000", "F0M0", "M800", "M500", "C400"] { push(br) }
        case .hires:
            for br in ["RS01", "RSM1", "F000", "F0M0", "M800", "M500", "C400"] { push(br) }
        case .lossless:
            for br in ["F000", "F0M0", "M800", "M500", "C400"] { push(br) }
        case .higher, .exhigh:
            for br in ["M800", "M500", "C400"] { push(br) }
        case .standard:
            for br in ["M500", "C400"] { push(br) }
        }
        return ladder
    }

    static func quality(ofBR br: String, verified: AudioQuality?, requested: AudioQuality) -> AudioQuality? {
        if let verified { return verified }
        guard let spec = all[br] else { return nil }
        if requested == .sky && (br == "Q0M1" || br == "Q001") { return .sky }
        return spec.tier
    }
}

// MARK: - Device & Auth Models

struct QQDeviceInfo: Codable, Sendable {
    var openID: String
    var androidID: String
    var fingerprint: String
    var imei: String
    var kernel: String
    var qimei: String?
    var qimei36: String?
    var qimeiExpiry: TimeInterval?
    var uid: String?
    var sid: String?

    static func generate() -> QQDeviceInfo {
        var digits = (0..<14).map { _ in Int.random(in: 0...9) }
        var sum = 0
        for i in 0..<14 {
            let v = i.isMultiple(of: 2) ? digits[i] : digits[i] * 2
            sum += v > 9 ? v - 9 : v
        }
        digits.append((10 - (sum % 10)) % 10)
        return QQDeviceInfo(
            openID: QQMusicHelpers.randomHex(32),
            androidID: QQMusicHelpers.randomHex(16),
            fingerprint: "xiaomi/iarim/sagit:10/eomam.200122.001/\(Int.random(in: 1_000_000...9_999_999)):user/release-keys",
            imei: digits.map(String.init).joined(),
            kernel: "Linux 5.4.0-54-generic-\(QQMusicHelpers.randomHex(8)) (android-build@google.com)"
        )
    }
}

struct QQCollectionCredential: Sendable, Equatable {
    let id: String
    let key: String
    let loginType: Int
    var encryptedID: String

    var cookie: String {
        "uin=\(id); qqmusic_uin=\(id); qm_keyst=\(key); qqmusic_key=\(key)"
    }
}

struct QQSongDetailInfo: Sendable {
    let mediaMid: String?
    let duration: Double?
    let fileSizes: [String: Double]
}

struct QQPlaybackRefusal: Sendable {
    enum Kind: Sendable {
        case loginExpired
        case loginUnrecognized
        case needsMembership
        case needsLogin
        case refused(Int)
        case fileMissing
        case http(Int)
        case invalidResponse
    }

    let kind: Kind

    var weight: Int {
        switch kind {
        case .loginExpired, .loginUnrecognized: return 5
        case .needsMembership, .needsLogin: return 4
        case .refused: return 3
        case .fileMissing: return 2
        case .http, .invalidResponse: return 1
        }
    }

    var isDefinite: Bool {
        switch kind {
        case .needsMembership, .needsLogin, .refused, .fileMissing: return true
        case .loginExpired, .loginUnrecognized, .http, .invalidResponse: return false
        }
    }

    var message: String {
        switch kind {
        case .loginExpired: return "登录已失效，请重新登录"
        case .loginUnrecognized: return "登录未被识别，请重新登录后再试"
        case .needsMembership: return "当前账号没有播放权限（需会员、购买专辑或无版权）"
        case .needsLogin: return "需要登录会员账号"
        case .refused(let code): return "播放请求被拒绝（\(code)）"
        case .fileMissing: return "音频节点上没有这首歌的文件"
        case .http(let status): return "播放接口响应异常（HTTP \(status)）"
        case .invalidResponse: return "播放接口返回了无法识别的数据"
        }
    }

    static func moreTelling(_ lhs: QQPlaybackRefusal?, _ rhs: QQPlaybackRefusal?) -> QQPlaybackRefusal? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return rhs.weight > lhs.weight ? rhs : lhs
    }
}

enum QQMusicRPCError: LocalizedError {
    case authRequired(String, code: Int? = nil)
    case server(String, code: Int? = nil, data: [String: Any]? = nil)
    case invalidResponse(String)
    case invalidArgument(String)
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .authRequired(let message, _): return message
        case .server(let message, _, _): return message
        case .invalidResponse: return "音乐平台响应格式异常，请稍后重试"
        case .invalidArgument(let message): return message
        case .notFound(let message): return message
        }
    }

    var isAuthRequired: Bool {
        if case .authRequired = self { return true }
        return false
    }

    var rpcCode: Int? {
        switch self {
        case .authRequired(_, let code): return code
        case .server(_, let code, _): return code
        default: return nil
        }
    }
}

// MARK: - Auth Helpers

enum QQMusicAuth {
    static func hasUsableAccountID(_ raw: String?) -> Bool {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return false }
        return v != "0" && v != "o0"
    }

    static func normalizedUIN(_ raw: String?) -> String {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return "" }
        return v.hasPrefix("o") ? String(v.dropFirst()) : v
    }

    static func accountID(from cookies: [String: String]) -> String {
        for key in ["str_musicid", "musicid", "qqmusic_uin", "uin", "wxuin", "pt2gguin", "userid"] {
            if hasUsableAccountID(cookies[key]) {
                return cookies[key]!.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return "0"
    }

    static func uin(of cookies: [String: String]) -> String {
        normalizedUIN(accountID(from: cookies))
    }

    static func isLoggedIn(_ cookies: [String: String]) -> Bool {
        !cookies.isEmpty && hasUsableAccountID(accountID(from: cookies))
    }

    static func isWeChatLogin(_ cookies: [String: String]) -> Bool {
        hasUsableAccountID(cookies["wxuin"]) || !(cookies["wxopenid"]?.isEmpty ?? true)
    }

    static func playlistUIN(of cookies: [String: String]) -> String {
        if isWeChatLogin(cookies) && !hasUsableAccountID(cookies["p_uin"]) && !hasUsableAccountID(cookies["pt2gguin"]) {
            return normalizedUIN(cookies["wxuin"] ?? "0")
        }
        for key in ["uin", "p_uin", "pt2gguin", "str_musicid", "musicid"] {
            if hasUsableAccountID(cookies[key]) { return normalizedUIN(cookies[key]) }
        }
        return "0"
    }

    static func playlistIdentityCandidates(of cookies: [String: String]) -> [String] {
        let raw: [String?] = [cookies["p_uin"], cookies["pt2gguin"], cookies["uin"], cookies["wxuin"], playlistUIN(of: cookies), "0"]
        var out: [String] = []
        for value in raw {
            guard let value, hasUsableAccountID(value) || value == "0" else { continue }
            let normalized = normalizedUIN(value)
            if !out.contains(normalized) { out.append(normalized) }
        }
        return out
    }

    static func gtk(of cookies: [String: String]) -> Int {
        let key = cookies["qqmusic_key"] ?? cookies["qm_keyst"] ?? cookies["musickey"]
            ?? cookies["wxskey"] ?? cookies["p_skey"] ?? cookies["skey"] ?? ""
        return key.isEmpty ? 5381 : QQMusicHelpers.hash5381(key)
    }

    static func loginKey(of cookies: [String: String]) -> String {
        for key in ["qm_keyst", "qqmusic_key", "musickey", "music_key", "wxskey", "wx_skey", "p_skey"] {
            if let value = cookies[key], !value.isEmpty { return value }
        }
        return ""
    }

    static func cookieHeader(from cookies: [String: String], includeCompatUIN: Bool = true) -> String {
        let order = [
            "uin", "wxuin", "p_uin", "wxopenid", "qm_keyst", "qqmusic_key",
            "music_key", "wxskey", "wx_skey", "musickey", "p_skey", "skey", "pt4_token",
        ]
        var pairs: [String] = []
        for key in order {
            if let value = cookies[key], !value.isEmpty {
                pairs.append("\(key)=\(value)")
            }
        }
        if includeCompatUIN && !hasUsableAccountID(cookies["uin"]) {
            if let wxuin = cookies["wxuin"], !wxuin.isEmpty {
                pairs.insert("uin=\(wxuin)", at: 0)
            } else if let strID = cookies["str_musicid"], hasUsableAccountID(strID) {
                pairs.insert("uin=\(strID)", at: 0)
            } else if let musicID = cookies["musicid"], hasUsableAccountID(musicID) {
                pairs.insert("uin=\(musicID)", at: 0)
            }
        }
        return pairs.joined(separator: "; ")
    }

    static func collectionCredential(from cookies: [String: String]) -> QQCollectionCredential? {
        var rawID: String?
        for key in ["str_musicid", "musicid", "qqmusic_uin", "uin", "wxuin", "pt2gguin", "userid"] {
            let n = normalizedUIN(cookies[key])
            if !n.isEmpty, n.count <= 19, n.allSatisfy(\.isNumber), n.contains(where: { $0 != "0" }) {
                rawID = n
                break
            }
        }
        var foundKey: String?
        for key in ["musickey", "qqmusic_key", "qm_keyst", "music_key", "wxskey", "wx_skey"] {
            if let v = cookies[key], !v.isEmpty { foundKey = v; break }
        }
        guard let rawID, let foundKey else { return nil }
        let trimmed = rawID.drop(while: { $0 == "0" })
        let id = trimmed.isEmpty ? "0" : String(trimmed)
        let ltRaw = cookies["music_login_type"] ?? cookies["tmeLoginType"]
        let loginType: Int
        if let ltRaw, let parsed = Int(ltRaw) {
            loginType = parsed
        } else {
            loginType = (isWeChatLogin(cookies) || cookies["login_type"] == "2") ? 1 : 2
        }
        let encryptedID = cookies["encryptUin"] ?? cookies["encrypt_uin"] ?? ""
        return QQCollectionCredential(id: id, key: foundKey, loginType: loginType, encryptedID: encryptedID)
    }

    static func isPlaceholderNickname(_ value: String?) -> Bool {
        let stripped = (value ?? "").replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        return stripped.isEmpty || stripped.hasPrefix("QQ音乐用户")
    }

    static func usableNickname(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !isPlaceholderNickname(trimmed) else { return nil }
        return trimmed
    }

    static func ptNickname(from cookies: [String: String]) -> String? {
        guard let key = cookies.keys.sorted().first(where: { $0.hasPrefix("ptnick") }),
              var text = cookies[key], !text.isEmpty else { return nil }
        if let decoded = text.removingPercentEncoding { text = decoded }
        if text.count.isMultiple(of: 2),
           let data = QQMusicHelpers.hexData(text),
           let utf8 = String(data: data, encoding: .utf8),
           !utf8.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return usableNickname(utf8)
        }
        return usableNickname(text)
    }

    static func fallbackNickname(from cookies: [String: String]) -> String {
        if let pt = ptNickname(from: cookies) { return pt }
        let rawPT = Set(cookies.filter { $0.key.hasPrefix("ptnick") }.values)
        for key in ["nick", "nickname"] {
            if let nick = usableNickname(cookies[key]), !rawPT.contains(nick) {
                return nick
            }
        }
        let clean = uin(of: cookies)
        return clean.isEmpty ? "QQ音乐用户" : "QQ音乐用户 \(clean)"
    }

    static func avatarURL(in info: [String: Any]) -> String? {
        for key in ["logo", "headpic", "headurl", "avatar", "avatarUrl", "avatarurl", "pic"] {
            let raw = QQMusicHelpers.str(info[key]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            var u = raw
            if u.hasPrefix("//") { u = "https:" + u }
            else if u.hasPrefix("http://") { u = "https://" + u.dropFirst(7) }
            if u.hasPrefix("https://") { return u }
        }
        return nil
    }

    static func loginResponseToCredentials(_ data: [String: Any], defaultLoginType: Int) throws -> (credentials: [String: String], nickname: String) {
        let candidates = [QQMusicHelpers.str(data["str_musicid"]), QQMusicHelpers.str(data["musicid"])]
        guard let id = candidates.first(where: { !$0.isEmpty && $0 != "0" }) else {
            throw QQMusicRPCError.invalidResponse("QQ Music credentials")
        }
        let key = QQMusicHelpers.str(data["musickey"])
        guard !key.isEmpty else {
            throw QQMusicRPCError.invalidResponse("QQ Music credentials")
        }
        let loginType = QQMusicHelpers.optionalInt(data["loginType"]) ?? defaultLoginType
        var result: [String: String] = [
            "uin": id,
            "str_musicid": id,
            "qqmusic_key": key,
            "qm_keyst": key,
            "musickey": key,
            "music_login_type": String(loginType),
        ]
        if loginType == 1 { result["wxuin"] = "o\(id)" }
        for k in ["encryptUin", "openid", "unionid", "refresh_token", "refresh_key", "musickeyCreateTime", "keyExpiresIn", "logo", "nick"] {
            let v = QQMusicHelpers.str(data[k])
            if !v.isEmpty { result[k] = v }
        }
        if loginType == 1, let openid = result["openid"] {
            result["wxopenid"] = openid
        }
        return (result, result["nick"] ?? "QQ 音乐用户")
    }
}

// MARK: - General Helpers & Model Mapping

enum QQMusicHelpers {
    static func str(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "" }
            return n.stringValue
        }
        return ""
    }

    static func int(_ value: Any?) -> Int {
        optionalInt(value) ?? 0
    }

    static func optionalInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = value as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let d = value as? Double, d.isFinite { return d }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
            return d
        }
        return nil
    }

    static func firstDefined(_ values: Any?...) -> Any? {
        for v in values where v != nil && !(v is NSNull) {
            return v
        }
        return nil
    }

    static func randomHex(_ count: Int) -> String {
        let chars = Array("0123456789abcdef")
        var out = ""
        out.reserveCapacity(count)
        for _ in 0..<count {
            out.append(chars[Int.random(in: 0..<16)])
        }
        return out
    }

    static func hexData(_ hex: String) -> Data? {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }

    static func searchID() -> String {
        var out = String(Int.random(in: 1...9))
        for _ in 0..<17 { out.append(String(Int.random(in: 0...9))) }
        return out
    }

    static func hash33(_ text: String) -> Int {
        var e: Int64 = 0
        for unit in text.utf16 {
            e = (e &+ (e &<< 5) &+ Int64(unit)) & 0x7FFF_FFFF
        }
        return Int(e)
    }

    static func hash5381(_ text: String) -> Int {
        var e: Int64 = 5381
        for unit in text.utf16 {
            e = (e &+ (e &<< 5) &+ Int64(unit)) & 0x7FFF_FFFF
        }
        return Int(e)
    }

    static func percentEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func queryString(_ params: [(String, String)]) -> String {
        params.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
    }

    static func formEncode(_ fields: [String: String]) -> String {
        fields.keys.sorted().map { "\(percentEncode($0))=\(percentEncode(fields[$0] ?? ""))" }.joined(separator: "&")
    }

    static func photoURL(mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T002R\(size)M000\(mid).jpg")
    }

    static func singerPhotoURL(mid: String?, size: String = "300x300") -> URL? {
        guard let mid, !mid.isEmpty else { return nil }
        return URL(string: "https://y.gtimg.cn/music/photo_new/T001R\(size)M000\(mid).jpg")
    }

    static func decodeJSONStringValue(_ value: String) -> String {
        let wrapped = "\"\(value)\""
        if let data = wrapped.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return value
    }

    static func normalizedImageURL(_ raw: Any?) -> URL? {
        guard let rawString = raw as? String else { return nil }
        var value = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        value = decodeJSONStringValue(value.replacingOccurrences(of: "\\/", with: "/"))
        guard !value.hasPrefix("data:image") else { return nil }
        if value.hasPrefix("http://") {
            value = "https://" + value.dropFirst(7)
        } else if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("/") {
            value = "https://y.gtimg.cn" + value
        } else if !value.hasPrefix("https://") {
            value = "https://y.gtimg.cn/" + value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        guard let url = URL(string: value), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func parseJSONText(_ text: String) -> [String: Any]? {
        guard !text.isEmpty else { return nil }
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("while(1);") { trimmed = String(trimmed.dropFirst(9)) }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              end > start else { return nil }
        let slice = String(trimmed[start...end])
        guard let data = slice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    static func nestedArray(_ obj: [String: Any], path: [String]) -> [[String: Any]] {
        var current: Any = obj
        for key in path {
            guard let dict = current as? [String: Any], let next = dict[key] else { return [] }
            current = next
        }
        return current as? [[String: Any]] ?? []
    }

    static func plainText(_ value: Any?) -> String {
        var s = str(value)
        guard !s.isEmpty else { return "" }
        s = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        if let regex = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                if let code = UInt32(ns.substring(with: match.range(at: 1))),
                   let scalar = UnicodeScalar(min(code, 0x10FFFF)) {
                    s = (s as NSString).replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeCommentEmoji(_ raw: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\[em\](e\d+)\[/em\]"#) else { return raw }
        var result = raw
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let code = ns.substring(with: match.range(at: 1))
            let emoji = QQMusicConstants.commentEmojis[code] ?? ""
            result = (result as NSString).replacingCharacters(in: match.range, with: emoji)
        }
        return result
    }

    static func normalizedAlbumMID(_ id: String) -> String {
        if id.hasPrefix("qq-album-") {
            return String(id.dropFirst(9).split(separator: "-").first ?? "")
        }
        return id
    }

    static func parseFlacTier(_ bytes: Data) -> AudioQuality? {
        guard bytes.count >= 42,
              bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 else {
            return nil
        }
        var offset = 4
        while offset + 4 <= bytes.count {
            let h = bytes[offset]
            let isLast = (h & 0x80) != 0
            let blockType = h & 0x7F
            let len = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            if blockType == 0 && len >= 18 && offset + 18 <= bytes.count {
                let b10 = Int(bytes[offset + 10])
                let b11 = Int(bytes[offset + 11])
                let b12 = Int(bytes[offset + 12])
                let b13 = Int(bytes[offset + 13])
                let sampleRate = (b10 << 12) | (b11 << 4) | (b12 >> 4)
                let bitDepth = (((b12 & 0x01) << 4) | (b13 >> 4)) + 1
                return (sampleRate > 48_000 || bitDepth > 16) ? .hires : .lossless
            }
            offset += len
            if isLast { break }
        }
        return nil
    }

    static func unwrapSong(_ item: [String: Any]) -> [String: Any] {
        if item["songmid"] != nil || item["mid"] != nil || item["songname"] != nil {
            return item
        }
        for key in ["songInfo", "songinfo", "track_info", "trackInfo", "data", "song"] {
            if let nested = item[key] as? [String: Any] {
                let unwrapped = unwrapSong(nested)
                if unwrapped["songmid"] != nil || unwrapped["mid"] != nil || unwrapped["songname"] != nil {
                    return unwrapped
                }
            }
        }
        return item
    }

    static func mapSong(_ raw: [String: Any], includeCredits: Bool = true) -> ProviderSong? {
        let mid = str(firstDefined(raw["songmid"], raw["mid"]))
        let sid = int(firstDefined(raw["songid"], raw["id"]))
        guard !mid.isEmpty || sid > 0 else { return nil }

        let singers = (raw["singer"] as? [[String: Any]]) ?? (raw["songer"] as? [[String: Any]]) ?? []
        var artistNames: [String] = []
        var artistRefs: [ProviderArtist] = []
        for s in singers {
            let name = str(s["name"])
            guard !name.isEmpty else { continue }
            artistNames.append(name)
            if includeCredits {
                let smid = str(firstDefined(s["mid"], s["singermid"]))
                artistRefs.append(ProviderArtist(
                    id: smid,
                    name: name,
                    coverURL: singerPhotoURL(mid: smid),
                    source: .qq
                ))
            }
        }

        let albumDict = raw["album"] as? [String: Any] ?? [:]
        let albumName = str(firstDefined(albumDict["name"], raw["albumname"], raw["albumName"]))
        let albumMid = str(firstDefined(albumDict["mid"], raw["albummid"], raw["albumMID"]))
        let interval = int(raw["interval"])
        let pay = raw["pay"] as? [String: Any] ?? [:]
        let fee = int(firstDefined(raw["fee"], pay["pay_play"], pay["payplay"]))
        let file = raw["file"] as? [String: Any] ?? [:]
        let mediaMid = str(firstDefined(file["media_mid"], raw["strMediaMid"], raw["media_mid"]))

        return ProviderSong(
            id: sid,
            name: str(firstDefined(raw["songname"], raw["name"])),
            artists: artistNames.joined(separator: " / "),
            album: albumName,
            coverURL: photoURL(mid: albumMid),
            duration: TimeInterval(interval),
            source: .qq,
            qqMid: mid.isEmpty ? nil : mid,
            qqMediaMid: mediaMid.isEmpty ? nil : mediaMid,
            qqAlbumMID: includeCredits && !albumMid.isEmpty ? albumMid : nil,
            qqArtistReferences: includeCredits && !artistRefs.isEmpty ? artistRefs : nil,
            fee: fee
        )
    }

    struct PlaylistCredits: Sendable {
        var creatorName: String?
        var creatorAvatarURL: String?
        var playCount: Int?
        var description: String?
    }

    static func playlistCredits(_ item: [String: Any]) -> PlaylistCredits {
        var out = PlaylistCredits()
        let creator = item["creator"] as? [String: Any] ?? [:]
        let nameCandidates: [Any?] = [
            creator["nick"], creator["name"], item["nickname"], item["nick"],
            item["host_nick"], item["hostname"], item["creator_name"],
        ]
        if let name = nameCandidates.map({ str($0).trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
            out.creatorName = name
        }
        let avatarCandidates: [Any?] = [creator["avatar"], creator["headurl"], item["headurl"], item["avatar"]]
        if let avatar = avatarCandidates.compactMap({ normalizedImageURL($0) }).first {
            out.creatorAvatarURL = avatar.absoluteString
        }
        let playCandidates: [Any?] = [item["play_cnt"], item["listennum"], item["listen_num"], item["visitnum"], item["playcnt"]]
        if let played = playCandidates.map({ int($0) }).first(where: { $0 > 0 }) {
            out.playCount = played
        }
        let desc = plainText(item["desc"])
        if !desc.isEmpty { out.description = desc }
        return out
    }

    static func mapDissPlaylist(_ item: [String: Any]) -> (playlist: ProviderPlaylist, isLiked: Bool, credits: PlaylistCredits)? {
        let rawName = str(firstDefined(item["dirName"], item["diss_name"], item["dissname"], item["name"], item["title"], item["dissName"]))
        let dirid = int(firstDefined(item["dirid"], item["dirId"]))
        let dissid = int(firstDefined(item["dissid"], item["diss_id"], item["dissId"]))
        let tid = int(item["tid"])
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        if dirid == 201 || (dirid == 0 && ["我喜欢", "我的喜欢", "喜欢的音乐"].contains(trimmed)) {
            let count = int(firstDefined(item["songNum"], item["song_cnt"], item["songnum"], item["total_song_num"]))
            var pl = ProviderPlaylist(
                id: QQMusicConstants.likedPlaylistID,
                name: "我的喜欢",
                coverURL: URL(string: QQMusicConstants.likedCoverURL),
                trackCount: count,
                source: .qq
            )
            pl.isOwned = true
            pl.isSubscribed = false
            return (pl, true, PlaylistCredits())
        }

        if dissid == 0 && tid == 0 && dirid > 0 { return nil }
        let id = dissid > 0 ? dissid : (tid > 0 ? tid : (dirid > 0 ? dirid : int(item["id"])))
        guard id > 0, !trimmed.isEmpty else { return nil }

        var cover: URL?
        for k in ["diss_cover", "dir_pic_url", "logo", "albumPicUrl", "bigpicUrl", "picUrl", "picurl", "pic_url", "cover", "cover_url", "headurl", "imgurl"] {
            if let url = normalizedImageURL(item[k]) {
                cover = url
                break
            }
        }
        let count = int(firstDefined(item["songNum"], item["song_cnt"], item["songnum"], item["total_song_num"], item["song_count"]))
        var pl = ProviderPlaylist(id: id, name: trimmed, coverURL: cover, trackCount: count, source: .qq)
        if dirid > 0 {
            pl.qq = QQPlaylistReference(directoryID: dirid, isRadio: nil)
        }
        return (pl, false, playlistCredits(item))
    }

    static func mapFeedPlaylist(_ row: [String: Any]?) -> (playlist: ProviderPlaylist, isLiked: Bool, credits: PlaylistCredits)? {
        guard let row, var basic = row["basic"] as? [String: Any] else { return nil }
        if let cover = basic["cover"] as? [String: Any] {
            for k in ["default_url", "big_url", "medium_url", "small_url"] {
                let s = str(cover[k])
                if !s.isEmpty {
                    basic["picurl"] = s
                    break
                }
            }
        }
        return mapDissPlaylist(basic)
    }

    static func toplistMovement(_ raw: [String: Any]) -> (previousRank: Int?, growthRatio: Double?) {
        let rank = int(raw["rank"])
        guard rank > 0, let type = optionalInt(raw["rankType"]) else { return (nil, nil) }
        let val = str(raw["rankValue"])
        if type == 1 || type == 2 {
            guard let delta = Int(val) else { return (nil, nil) }
            let prev = type == 1 ? rank + delta : rank - delta
            return prev > 0 ? (prev, nil) : (nil, nil)
        }
        if type == 3 { return (rank, nil) }
        if type == 4 { return (0, nil) }
        if type == 6 {
            if let ratio = Double(val.replacingOccurrences(of: "%", with: "")), ratio.isFinite {
                return (nil, ratio)
            }
        }
        return (nil, nil)
    }
}
