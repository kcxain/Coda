import CryptoKit
import Foundation

// MARK: - WBI Signer

enum BilibiliWBISigner {
    private static let mixinTable = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13
    ]

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let forbidden = CharacterSet(charactersIn: "!'()*")

    static func extractKey(from urlString: String?) -> String? {
        guard let urlString, !urlString.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"/([0-9a-fA-F]{32})\."#),
              let match = regex.firstMatch(in: urlString, range: NSRange(location: 0, length: (urlString as NSString).length))
        else { return nil }
        return (urlString as NSString).substring(with: match.range(at: 1))
    }

    static func encodeQuery(_ params: [String: String], signing: Bool = false) -> String {
        params.keys.sorted().map { key in
            let raw = params[key] ?? ""
            let cleaned = signing ? raw.components(separatedBy: forbidden).joined() : raw
            let ek = key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? key
            let ev = cleaned.addingPercentEncoding(withAllowedCharacters: unreserved) ?? cleaned
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    static func sign(_ params: [String: String], imgKey: String, subKey: String, timestamp: Int = Int(Date().timeIntervalSince1970)) throws -> String {
        let combined = Array(imgKey + subKey)
        guard combined.count == 64 else {
            throw BilibiliError.network("未取得有效的 WBI 密钥")
        }
        let mixinKey = String(mixinTable.map { combined[$0] })
        var all = params
        all["wts"] = String(timestamp)
        let encoded = encodeQuery(all, signing: true)
        let digest = Insecure.MD5.hash(data: Data((encoded + mixinKey).utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(encoded)&w_rid=\(digest)"
    }
}

// MARK: - No-Redirect Delegate (for b23.tv / bili2233.cn)

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - Bilibili API Client

actor BilibiliClient {
    enum RequestStage: String, Sendable {
        case search, suggestions, account, sign, fingerprint
        case favorites, video, artist, albums, related, recommendations, charts
        case comments, lyrics, audio, shortLink, media, qr, api
    }

    struct AccountInspection: Sendable {
        let profile: PlatformProfile
        let isMember: Bool
        let membershipName: String
    }

    struct QRCodeSession: Sendable {
        let key: String
        let url: String
    }

    enum QRPollStatus: Sendable {
        case waiting
        case scanned
        case expired
        case confirmed(cookies: [String: String], callbackURL: String)
        case error(String)
    }

    private struct CacheEntry {
        /// Store raw UTF-8 JSON bytes instead of an expanded `JSONValue` AST
        /// (~15x smaller memory footprint, zero persistent `_DictionaryStorage` bloat).
        let rawJSON: Data
        let expiresAt: Date
        let group: String
    }

    private static let maxCacheEntries = 16
    private static let maxCacheBytes = 2 * 1024 * 1024

    private struct CooldownEntry {
        let until: Date
        let error: BilibiliError
    }

    private let session: URLSession
    private let noRedirectDelegate = NoRedirectSessionDelegate()
    private lazy var noRedirectSession: URLSession = NativePlatformHTTP.makeEphemeralSession(
        requestTimeout: 10, resourceTimeout: 15, proxyPolicy: .direct, delegate: noRedirectDelegate
    )

    private var sessionCredentials: [String: String] = [:]
    private var guestFingerprint: [String: String] = [:]
    private var wbiKeys: (img: String, sub: String, expiresAt: Date)?
    private var cache: [String: CacheEntry] = [:]
    private var cooldowns: [String: CooldownEntry] = [:]
    private var nextSearchTime: Date = .distantPast
    private var preferredHosts: [String: Int] = [:]
    private var lastStreamHost: [String: (host: String, until: Date)] = [:]

    private let audioCacheDir: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CodaBilibiliAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        self.session = NativePlatformHTTP.makeEphemeralSession(
            requestTimeout: 15, resourceTimeout: 30, proxyPolicy: .direct
        )
    }

    // MARK: - Session Management

    func setSession(_ credentials: [String: String]?) {
        let next = credentials ?? [:]
        if next != sessionCredentials {
            sessionCredentials = next
            wbiKeys = nil
            cache.removeAll()
            cooldowns.removeAll()
        }
    }

    func currentCredentials() -> [String: String] {
        sessionCredentials
    }

    func invalidate(group: String) {
        cache = cache.filter { $0.value.group != group }
    }

    func clearTransientCache() {
        cache.removeAll()
        preferredHosts.removeAll()
        lastStreamHost.removeAll()
    }

    private func mergedCookieFields(override: [String: String]? = nil) -> [String: String] {
        if let override {
            var merged = guestFingerprint
            for (k, v) in override { merged[k] = v }
            return merged
        }
        var merged = guestFingerprint
        for (k, v) in sessionCredentials { merged[k] = v }
        return merged
    }

    private func cookieHeader(for fields: [String: String]) -> String? {
        let parts = BilibiliConstants.credentialKeys.compactMap { key -> String? in
            guard let value = fields[key], BilibiliValidators.safeCookie(value) else { return nil }
            return "\(key)=\(value)"
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private func ensureDeviceFingerprint() async {
        let merged = mergedCookieFields()
        if BilibiliValidators.safeCookie(merged["buvid3"]) || BilibiliValidators.safeCookie(merged["buvid4"]) {
            return
        }
        if let fp = try? await get(
            "frontend/finger/spi",
            params: [:],
            stage: .fingerprint,
            ttl: 3600,
            group: "device"
        ) {
            if let b3 = fp["b_3"]?.string, BilibiliValidators.safeCookie(b3) {
                guestFingerprint["buvid3"] = b3
            }
            if let b4 = fp["b_4"]?.string, BilibiliValidators.safeCookie(b4) {
                guestFingerprint["buvid4"] = b4
            }
        }
    }

    private func ensureWBIKeys() async throws -> (String, String) {
        if let cached = wbiKeys, cached.expiresAt > Date() {
            return (cached.img, cached.sub)
        }
        let nav = try await get(
            "web-interface/nav",
            params: [:],
            stage: .sign,
            ttl: 600,
            group: "nav",
            allowGuestNav: true
        )
        guard let imgKey = BilibiliWBISigner.extractKey(from: nav["wbi_img"]?["img_url"]?.string),
              let subKey = BilibiliWBISigner.extractKey(from: nav["wbi_img"]?["sub_url"]?.string) else {
            throw BilibiliError.network("未取得有效的 WBI 密钥")
        }
        wbiKeys = (imgKey, subKey, Date().addingTimeInterval(600))
        return (imgKey, subKey)
    }

    // MARK: - Core HTTP

    private func checkCooldown(stage: RequestStage) throws {
        let key = stage.rawValue
        if let entry = cooldowns[key] {
            if entry.until > Date() {
                throw entry.error
            }
            cooldowns.removeValue(forKey: key)
        }
    }

    private func recordCooldown(stage: RequestStage, seconds: TimeInterval, error: BilibiliError) {
        let key = stage.rawValue
        let until = Date().addingTimeInterval(seconds)
        if let existing = cooldowns[key], existing.until >= until { return }
        cooldowns[key] = CooldownEntry(until: until, error: error)
    }

    private func paceIfNeeded(stage: RequestStage) async throws {
        guard stage == .search else { return }
        let now = Date()
        if nextSearchTime > now {
            let delay = nextSearchTime.timeIntervalSince(now)
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        nextSearchTime = Date().addingTimeInterval(0.75)
    }

    func get(
        _ path: String,
        params: [String: String] = [:],
        sign: Bool = false,
        stage: RequestStage = .api,
        ttl: TimeInterval = 60,
        group: String = "",
        allowGuestNav: Bool = false,
        overrideCredentials: [String: String]? = nil
    ) async throws -> JSONValue {
        let cacheKey = "\(stage.rawValue):\(path)?\(BilibiliWBISigner.encodeQuery(params))\(sign ? "#wbi" : "")"
        if ttl > 0, overrideCredentials == nil, let cached = cache[cacheKey], cached.expiresAt > Date(),
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: cached.rawJSON) {
            return decoded
        }

        let result = try await performRequest(
            path: path,
            params: params,
            form: nil,
            sign: sign,
            stage: stage,
            allowGuestNav: allowGuestNav,
            overrideCredentials: overrideCredentials
        ).data

        if ttl > 0, overrideCredentials == nil,
           let encoded = try? JSONEncoder().encode(result),
           encoded.count <= 512 * 1024 {
            let now = Date()
            if cache.count >= Self.maxCacheEntries {
                cache = cache.filter { $0.value.expiresAt > now }
            }
            cache[cacheKey] = CacheEntry(rawJSON: encoded, expiresAt: now.addingTimeInterval(ttl), group: group)
            trimCacheBudget()
        }
        return result
    }

    private func trimCacheBudget() {
        var totalBytes = cache.values.reduce(0) { $0 + $1.rawJSON.count }
        guard cache.count > Self.maxCacheEntries || totalBytes > Self.maxCacheBytes else { return }
        let sortedKeys = cache.sorted { $0.value.expiresAt < $1.value.expiresAt }.map(\.key)
        for key in sortedKeys {
            guard cache.count > Self.maxCacheEntries || totalBytes > Self.maxCacheBytes else { break }
            if let removed = cache.removeValue(forKey: key) {
                totalBytes -= removed.rawJSON.count
            }
        }
    }

    func post(
        _ path: String,
        form: [String: String],
        stage: RequestStage = .favorites
    ) async throws -> JSONValue {
        guard let csrf = sessionCredentials["bili_jct"], BilibiliValidators.hex32(csrf) else {
            throw BilibiliError.authRequired("请先登录哔哩哔哩")
        }
        var body = form
        body["csrf"] = csrf
        return try await performRequest(
            path: path,
            params: [:],
            form: body,
            sign: false,
            stage: stage,
            allowGuestNav: false,
            overrideCredentials: nil
        ).data
    }

    private func performRequest(
        path: String,
        params: [String: String],
        form: [String: String]?,
        sign: Bool,
        stage: RequestStage,
        allowGuestNav: Bool,
        overrideCredentials: [String: String]?
    ) async throws -> (data: JSONValue, response: HTTPURLResponse) {
        try checkCooldown(stage: stage)
        try await paceIfNeeded(stage: stage)

        let isFullURL = path.contains("://")
        let baseURL = isFullURL ? path : (BilibiliConstants.apiBase + path)

        if !isFullURL && path != "frontend/finger/spi" && path != "web-interface/nav"
            && overrideCredentials == nil {
            await ensureDeviceFingerprint()
        }

        let queryString: String
        if sign {
            let (imgKey, subKey) = try await ensureWBIKeys()
            queryString = try BilibiliWBISigner.sign(params, imgKey: imgKey, subKey: subKey)
        } else {
            queryString = BilibiliWBISigner.encodeQuery(params)
        }

        let fullURLString = queryString.isEmpty ? baseURL : "\(baseURL)?\(queryString)"
        guard let url = URL(string: fullURLString) else {
            throw BilibiliError.invalidResponse("请求地址无效")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(BilibiliConstants.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if stage == .search {
            request.setValue(BilibiliConstants.searchReferer, forHTTPHeaderField: "Referer")
            request.setValue(BilibiliConstants.searchOrigin, forHTTPHeaderField: "Origin")
        } else {
            request.setValue(BilibiliConstants.siteURL, forHTTPHeaderField: "Referer")
            request.setValue(BilibiliConstants.originURL, forHTTPHeaderField: "Origin")
        }

        if !isFullURL {
            let fields = mergedCookieFields(override: overrideCredentials)
            if let cookie = cookieHeader(for: fields) {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        }

        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(BilibiliWBISigner.encodeQuery(form).utf8)
        }

        let (rawData, urlResponse): (Data, URLResponse)
        do {
            (rawData, urlResponse) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch {
            throw BilibiliError.network("连接哔哩哔哩失败，请稍后再试")
        }

        guard let http = urlResponse as? HTTPURLResponse else {
            throw BilibiliError.network("网络响应异常")
        }

        let parsed: JSONValue?
        if let jsonObj = try? JSONSerialization.jsonObject(with: rawData) {
            parsed = JSONValue(any: jsonObj)
        } else {
            parsed = nil
        }

        // Suggestions endpoint returns `{ "result": { "tag": [...] } }` without `code`.
        if stage == .suggestions {
            guard http.statusCode == 200, let parsed else {
                throw BilibiliError.network("搜索建议获取失败")
            }
            return (parsed["result"] ?? parsed, http)
        }

        let status = http.statusCode
        let biliCode = parsed?["code"]?.int
        let message = parsed?["message"]?.string ?? ""
        let payload = parsed?["data"] ?? parsed?["result"]

        // Rate limit
        if status == 429 || biliCode == -509 || biliCode == -799 {
            let err = BilibiliError.rateLimited("请求过于频繁，请稍后再试（HTTP \(status)）")
            recordCooldown(stage: stage, seconds: 30, error: err)
            throw err
        }

        // Risk control / 412 / -412
        let is412 = status == 412 || biliCode == -412
        if is412 || status == 403 || status == 418 || biliCode == -352 || biliCode == -401 || biliCode == -403 {
            if sign && (biliCode == -403 || is412) {
                wbiKeys = nil
                invalidate(group: "nav")
            }
            if stage == .search && is412 {
                guestFingerprint.removeAll()
                invalidate(group: "device")
            }
            let err = BilibiliError.riskControl("访问受限，请稍后再试（HTTP \(status)\(biliCode.map { " · B站 \($0)" } ?? "")）")
            let pause: TimeInterval = (stage == .search && is412) ? 15 : 30
            recordCooldown(stage: stage, seconds: pause, error: err)
            throw err
        }

        // Guest nav returns code -101 along with public wbi_img keys.
        if allowGuestNav && biliCode == -101 && status == 200, let payload, payload["wbi_img"] != nil {
            return (payload, http)
        }

        if biliCode == -101 || status == 401 {
            throw BilibiliError.authRequired("登录状态已失效或需要登录哔哩哔哩")
        }

        if biliCode == -111 {
            throw BilibiliError.authRequired("请求校验失败（CSRF），请重新登录")
        }

        if biliCode == -10403 || biliCode == 6002003 {
            throw BilibiliError.regionBlocked("当前地区或账号无法访问")
        }

        if status == 404 || biliCode == -404 || biliCode == 62002 || biliCode == 62004 {
            throw BilibiliError.notFound("内容不存在或已下架")
        }

        guard status == 200, let biliCode else {
            throw BilibiliError.network("哔哩哔哩响应异常（HTTP \(status)）")
        }

        if biliCode != 0 {
            let reason = message.isEmpty ? "请求失败（B站 \(biliCode)）" : message
            throw BilibiliError.invalidResponse(reason)
        }

        if stage == .account {
            if payload?["isLogin"]?.bool == false {
                throw BilibiliError.authRequired("登录状态已失效，请重新登录")
            }
            guard payload?["isLogin"]?.bool == true else {
                throw BilibiliError.invalidResponse("未取得完整账号信息，请稍后再试")
            }
        }

        return (payload ?? .object([:]), http)
    }

    // MARK: - Account & QR Login

    func inspectAccount(credentials: [String: String]) async throws -> AccountInspection {
        let info = try await get(
            "web-interface/nav",
            params: [:],
            stage: .account,
            ttl: 0,
            overrideCredentials: credentials
        )
        guard let userID = BilibiliValidators.numberID(info["mid"]) else {
            throw BilibiliError.invalidResponse("未取得完整账号信息，请稍后再试")
        }
        if let expected = credentials["DedeUserID"], !expected.isEmpty, expected != userID {
            throw BilibiliError.authRequired("账号核对失败，请重新登录")
        }
        let nickname = BilibiliValidators.cleanText(info["uname"])
        let avatarURL = BilibiliValidators.normalizeImageURL(info["face"])?.absoluteString
        let vipType = info["vipType"]?.int ?? 0
        let vipStatus = info["vipStatus"]?.int ?? info["vip"]?["status"]?.int ?? 0
        let isMember = vipStatus == 1
        let profile = PlatformProfile(userID: userID, nickname: nickname, avatarURL: avatarURL, vipType: vipType)
        return AccountInspection(
            profile: profile,
            isMember: isMember,
            membershipName: isMember ? "VIP会员" : "非会员"
        )
    }

    func generateQR() async throws -> QRCodeSession {
        let data = try await get(BilibiliConstants.qrBase + "generate", stage: .qr, ttl: 0)
        guard let key = data["qrcode_key"]?.string,
              key.count >= 8, key.count <= 128,
              let url = data["url"]?.string,
              (url.hasPrefix("https://account.bilibili.com/") || url.hasPrefix("https://passport.bilibili.com/")) else {
            throw BilibiliError.network("登录二维码无效")
        }
        return QRCodeSession(key: key, url: url)
    }

    func pollQR(key: String) async throws -> QRPollStatus {
        let (data, http) = try await performRequest(
            path: BilibiliConstants.qrBase + "poll",
            params: ["qrcode_key": key],
            form: nil,
            sign: false,
            stage: .qr,
            allowGuestNav: false,
            overrideCredentials: nil
        )
        switch data["code"]?.int {
        case 86101:
            return .waiting
        case 86090:
            return .scanned
        case 86038:
            return .expired
        case 0:
            let callbackURL = data["url"]?.string ?? ""
            var cookies = Self.extractCookies(from: http, callbackURL: callbackURL)
            // Merge guest fingerprint so buvid3/buvid4 are preserved right away.
            await ensureDeviceFingerprint()
            for k in ["buvid3", "buvid4"] where cookies[k] == nil {
                if let val = guestFingerprint[k], BilibiliValidators.safeCookie(val) {
                    cookies[k] = val
                }
            }
            return .confirmed(cookies: cookies, callbackURL: callbackURL)
        default:
            return .error("扫码登录失败，请刷新二维码")
        }
    }

    private static func extractCookies(from response: HTTPURLResponse, callbackURL: String) -> [String: String] {
        var result: [String: String] = [:]
        if let url = response.url,
           let fields = response.allHeaderFields as? [String: String] {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
                if BilibiliConstants.credentialKeys.contains(cookie.name),
                   BilibiliValidators.safeCookie(cookie.value) {
                    result[cookie.name] = cookie.value
                }
            }
        }
        // Callback URL carries credentials as query params as a fallback.
        if (callbackURL.hasPrefix("https://passport.bilibili.com/") || callbackURL.hasPrefix("https://www.bilibili.com/")),
           let components = URLComponents(string: callbackURL) {
            for item in components.queryItems ?? [] {
                guard BilibiliConstants.credentialKeys.contains(item.name),
                      result[item.name] == nil,
                      let raw = item.value, !raw.isEmpty else { continue }
                let value = item.name == "SESSDATA"
                    ? (raw.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? raw)
                    : raw
                if BilibiliValidators.safeCookie(value) {
                    result[item.name] = value
                }
            }
        }
        return result
    }

    // MARK: - Search, Video & Discovery Endpoints

    func resolveShortLink(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw BilibiliError.notFound("短链接无效")
        }
        var request = URLRequest(url: url)
        request.setValue(BilibiliConstants.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliConstants.siteURL, forHTTPHeaderField: "Referer")
        let (_, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              location.range(of: #"^https?://(?:(?:www|m)\.)?bilibili\.com/video/"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            throw BilibiliError.notFound("短链接没有指向哔哩哔哩视频")
        }
        return location
    }

    func videoView(bvid: String? = nil, aid: String? = nil) async throws -> JSONValue {
        var params: [String: String] = [:]
        if let bvid, let valid = BilibiliValidators.bv(bvid) {
            params["bvid"] = valid
        } else if let aid, let valid = BilibiliValidators.numberID(aid) {
            params["aid"] = valid
        } else {
            throw BilibiliError.notFound("无效的视频编号")
        }
        let row = try await get("web-interface/view", params: params, stage: .video, ttl: 600)
        guard let resolvedBV = BilibiliValidators.bv(row["bvid"]?.string),
              (bvid == nil || bvid == resolvedBV),
              (aid == nil || aid == row["aid"]?.string) else {
            throw BilibiliError.notFound("视频已失效或无法访问")
        }
        return row
    }

    func videoCards(hits: [JSONValue]) async throws -> [JSONValue] {
        let keys = Array(Set(hits.compactMap { row -> String? in
            guard BilibiliValidators.bv(row["bvid"]?.string) != nil,
                  let aid = BilibiliValidators.numberID(row["aid"]),
                  BilibiliValidators.numberID(row["cid"]) == nil else { return nil }
            return "av\(aid)"
        }))
        guard !keys.isEmpty else { return hits }
        let cards = try await get("article/cards", params: ["ids": keys.joined(separator: ",")], stage: .video, ttl: 300)
        return hits.map { row in
            guard let aid = BilibiliValidators.numberID(row["aid"]),
                  let card = cards["av\(aid)"]?.object,
                  card["bvid"]?.string == row["bvid"]?.string,
                  BilibiliValidators.numberID(card["aid"]) == aid,
                  BilibiliValidators.numberID(card["cid"]) != nil,
                  var merged = row.object else {
                return row
            }
            for (k, v) in card { merged[k] = v }
            return .object(merged)
        }
    }

    func searchType(keyword: String, page: Int, searchType: String, musicOnly: Bool) async throws -> JSONValue {
        var params: [String: String] = [
            "keyword": keyword,
            "page": String(max(1, page)),
            "page_size": "20",
            "search_type": searchType
        ]
        if searchType == "video" && musicOnly {
            params["tids"] = "3"
        }
        return try await get("web-interface/wbi/search/type", params: params, sign: true, stage: .search, ttl: 300)
    }

    func searchSuggestions(term: String) async throws -> [String] {
        let data = try await get(
            BilibiliConstants.suggestURL,
            params: [
                "term": term,
                "main_ver": "v1",
                "func": "suggest",
                "suggest_type": "accurate",
                "sub_type": "tag"
            ],
            stage: .suggestions,
            ttl: 300
        )
        return BilibiliModels.objectList(data["tag"])
            .map { BilibiliValidators.cleanText($0["value"] ?? $0["term"]) }
            .filter { !$0.isEmpty }
    }

    func fetchText(url: URL, maxBytes: Int = 524_288) async throws -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(BilibiliConstants.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliConstants.siteURL, forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= maxBytes,
              var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    // MARK: - Playback & DASH Audio Resolution

    func dashStreams(bvid: String, cid: String, expectedDurationMS: Int?, fresh: Bool = false) async throws -> [BilibiliAudioStream] {
        let group = "dash:\(bvid):\(cid)"
        if fresh { invalidate(group: group) }
        let result = try await get(
            "player/wbi/playurl",
            params: [
                "bvid": bvid,
                "cid": cid,
                "fnval": "4048",
                "fnver": "0",
                "fourk": "1",
                "qn": "80"
            ],
            sign: true,
            stage: .audio,
            ttl: fresh ? 0 : 120,
            group: group
        )
        return try BilibiliModels.parseDASHStreams(result: result, expectedDurationMS: expectedDurationMS)
    }

    /// Resolves a playable URL for `stream`:
    /// 1. Probes CDN URLs with the exact same `Referer`/`Origin`/`User-Agent` headers that
    ///    `RemoteAudioSource` sends, enabling instant incremental HTTP streaming (0 MB whole-file
    ///    RAM spike, works even for multi-hour 8K concerts).
    /// 2. Only for short (`<= 16 MB`) fragmented AAC tracks with Apple's roll-recovery + elst
    ///    duration quirk, downloads to a disk-backed temp file (`URLSession.download`) and remuxes
    ///    to ADTS `.aac` so CoreAudio gets exact duration & seeking.
    func resolvePlayableAudio(
        stream: BilibiliAudioStream,
        allStreams: [BilibiliAudioStream],
        bvid: String,
        cid: String,
        aid: String?
    ) async throws -> BilibiliResolvedAudio {
        let streamKey = "\(bvid):\(cid):\(stream.quality.rawValue)"
        let recent = lastStreamHost[streamKey]
        let previousHost = (recent != nil && recent!.until > Date()) ? recent!.host : nil

        // 1. Try direct authenticated HTTP streaming on the primary stream and fallbacks.
        let candidates = fallbackCandidates(primary: stream, allStreams: allStreams)
        for candidate in candidates {
            try Task.checkCancellation()
            switch await probeDirectStream(stream: candidate, previousHost: previousHost) {
            case .direct(let resolved):
                rememberHost(streamKey: streamKey, url: resolved.url)
                return resolved
            case .needsADTSRemux(let urlString, _):
                if let remuxed = await downloadAndRemuxShortAAC(
                    urlString: urlString,
                    stream: candidate,
                    bvid: bvid,
                    cid: cid
                ) {
                    return remuxed
                }
                // If remux fails or is cancelled, fall back to direct streaming if not cancelled.
                try Task.checkCancellation()
                let bitrate = candidate.bitrate
                return BilibiliResolvedAudio(
                    url: urlString,
                    durationMS: candidate.durationMS,
                    bitrate: bitrate,
                    size: candidate.expectedSize ?? 0,
                    format: candidate.formatExtension,
                    quality: candidate.quality
                )
            case .unavailable:
                continue
            }
        }

        // 2. Last-resort fallback: try iPhone PlayViewUnite alternate CDN URLs for AAC.
        if stream.codec == .aac {
            let mobileTracks = await fetchIPhoneAudioTracks(bvid: bvid, cid: cid, aid: aid, durationMS: stream.durationMS)
            if let mobile = mobileTracks.first(where: { $0.id == stream.id }) {
                let validURLs = mobile.urls.filter { BilibiliValidators.validMediaURL($0) }
                if !validURLs.isEmpty {
                    let mobileStream = BilibiliAudioStream(
                        id: stream.id, codec: stream.codec, urls: validURLs,
                        bitrate: stream.bitrate, quality: stream.quality, actual: stream.actual,
                        durationMS: stream.durationMS, expectedSize: mobile.size
                    )
                    if case .direct(let resolved) = await probeDirectStream(stream: mobileStream, previousHost: previousHost) {
                        rememberHost(streamKey: streamKey, url: resolved.url)
                        return resolved
                    }
                }
            }
        }

        throw BilibiliError.noStream("主备音频地址均无法读取，请稍后重试")
    }

    private enum ProbeOutcome {
        case direct(BilibiliResolvedAudio)
        case needsADTSRemux(urlString: String, totalSize: Int)
        case unavailable
    }

    private func fallbackCandidates(primary: BilibiliAudioStream, allStreams: [BilibiliAudioStream]) -> [BilibiliAudioStream] {
        var list = [primary]
        let others = allStreams
            .filter { $0.id != primary.id && $0.codec != .dolby }
            .sorted { $0.bitrate > $1.bitrate }
        list.append(contentsOf: others)
        return list
    }

    private func rememberHost(streamKey: String, url: String) {
        guard let host = URL(string: url)?.host else { return }
        if lastStreamHost.count >= 24 {
            if let oldest = lastStreamHost.min(by: { $0.value.until < $1.value.until })?.key {
                lastStreamHost.removeValue(forKey: oldest)
            }
        }
        lastStreamHost[streamKey] = (host, Date().addingTimeInterval(10))
    }

    private static func urlDeadline(_ raw: String) -> TimeInterval {
        guard let components = URLComponents(string: raw),
              let item = components.queryItems?.first(where: { ["deadline", "expire", "expires"].contains($0.name.lowercased()) }),
              let value = item.value, let num = Double(value) else {
            return .infinity
        }
        return value.count <= 10 ? num : (num / 1000.0)
    }

    private func probeDirectStream(stream: BilibiliAudioStream, previousHost: String?) async -> ProbeOutcome {
        let now = Date().timeIntervalSince1970
        let validURLs = stream.urls
            .filter { Self.urlDeadline($0) > now + 90 }
            .sorted { a, b in
                let ha = URL(string: a)?.host?.lowercased() ?? ""
                let hb = URL(string: b)?.host?.lowercased() ?? ""
                let ra = (preferredHosts[ha] ?? 0) - (ha == previousHost ? 10 : 0) - (ha.contains(".mcdn.") ? 1 : 0)
                let rb = (preferredHosts[hb] ?? 0) - (hb == previousHost ? 10 : 0) - (hb.contains(".mcdn.") ? 1 : 0)
                return ra > rb
            }

        for urlString in validURLs {
            if Task.isCancelled { return .unavailable }
            let host = URL(string: urlString)?.host ?? ""
            let outcome = await probeAuthenticated(urlString: urlString, stream: stream)
            switch outcome {
            case .direct, .needsADTSRemux:
                preferredHosts[host] = 1
                return outcome
            case .unavailable:
                preferredHosts[host] = -1
            }
        }
        return .unavailable
    }

    private func probeAuthenticated(urlString: String, stream: BilibiliAudioStream) async -> ProbeOutcome {
        guard let url = URL(string: urlString) else { return .unavailable }
        let headers = EncryptedAudio.downloadHeaders(for: url)

        func fetchRange(_ range: String) async -> (Data, HTTPURLResponse)? {
            var req = URLRequest(url: url)
            req.timeoutInterval = 4.0
            req.setValue(BilibiliConstants.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(BilibiliConstants.siteURL, forHTTPHeaderField: "Referer")
            req.setValue(BilibiliConstants.originURL, forHTTPHeaderField: "Origin")
            for (field, value) in headers { req.setValue(value, forHTTPHeaderField: field) }
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            req.setValue(range, forHTTPHeaderField: "Range")
            guard let (data, res) = try? await session.data(for: req),
                  let http = res as? HTTPURLResponse else { return nil }
            return (data, http)
        }

        guard let (head, headRes) = await fetchRange("bytes=0-4095"),
              headRes.statusCode == 206,
              head.count == 4096,
              let contentRange = headRes.value(forHTTPHeaderField: "Content-Range"),
              let totalSize = Self.parseTotalSize(contentRange: contentRange, expectedPrefix: "bytes 0-4095/"),
              totalSize >= 4096,
              (stream.expectedSize == nil || stream.expectedSize == totalSize),
              Self.isValidAudioInit(head, codec: stream.codec) else {
            return .unavailable
        }

        // Only short AAC tracks (<= 16 MB) with Apple's fragmented roll-recovery + elst layout
        // benefit from local ADTS remuxing; multi-hour concerts & FLAC/Dolby stream directly.
        if stream.codec == .aac,
           totalSize <= BilibiliADTSConverter.maxBytes,
           BilibiliADTSConverter.detectAppleLayout(head) != nil {
            return .needsADTSRemux(urlString: urlString, totalSize: totalSize)
        }

        let bitrate = stream.durationMS > 0 ? Int((Double(totalSize) * 8000.0 / Double(stream.durationMS)).rounded()) : stream.bitrate
        return .direct(BilibiliResolvedAudio(
            url: urlString,
            durationMS: stream.durationMS,
            bitrate: bitrate,
            size: totalSize,
            format: stream.formatExtension,
            quality: stream.quality
        ))
    }

    private func downloadAndRemuxShortAAC(
        urlString: String,
        stream: BilibiliAudioStream,
        bvid: String,
        cid: String
    ) async -> BilibiliResolvedAudio? {
        let baseKey = "\(bvid)_\(cid)_\(stream.id)"
        let target = audioCacheDir.appendingPathComponent("\(baseKey).aac")
        if FileManager.default.fileExists(atPath: target.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: target.path),
           let size = attrs[.size] as? Int, size >= 4096 {
            let bitrate = stream.durationMS > 0 ? Int((Double(size) * 8000.0 / Double(stream.durationMS)).rounded()) : stream.bitrate
            return BilibiliResolvedAudio(
                url: target.absoluteString,
                durationMS: stream.durationMS,
                bitrate: bitrate,
                size: size,
                format: "aac",
                quality: stream.quality
            )
        }

        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(BilibiliConstants.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(BilibiliConstants.siteURL, forHTTPHeaderField: "Referer")
        req.setValue(BilibiliConstants.originURL, forHTTPHeaderField: "Origin")
        for (field, value) in EncryptedAudio.downloadHeaders(for: url) {
            req.setValue(value, forHTTPHeaderField: field)
        }

        // Stream directly to a disk-backed temp file instead of buffering chunks in RAM.
        guard let (tempURL, response) = try? await session.download(for: req),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard (http.statusCode == 200 || http.statusCode == 206),
              let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let size = attrs[.size] as? Int,
              size >= 4096, size <= BilibiliADTSConverter.maxBytes,
              let data = try? Data(contentsOf: tempURL, options: .mappedIfSafe),
              Self.isValidAudioInit(data, codec: .aac),
              let adts = BilibiliADTSConverter.convertToADTS(data, expectedDurationMS: stream.durationMS) else {
            return nil
        }

        pruneAudioCacheIfNeeded()
        guard (try? adts.audio.write(to: target, options: .atomic)) != nil else { return nil }
        let bitrate = adts.durationMS > 0 ? Int((Double(adts.audio.count) * 8000.0 / Double(adts.durationMS)).rounded()) : stream.bitrate
        return BilibiliResolvedAudio(
            url: target.absoluteString,
            durationMS: adts.durationMS,
            bitrate: bitrate,
            size: adts.audio.count,
            format: "aac",
            quality: stream.quality
        )
    }

    private func pruneAudioCacheIfNeeded(maxFiles: Int = 12) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: audioCacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), urls.count >= maxFiles else { return }
        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for file in sorted.prefix(urls.count - maxFiles + 1) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func parseTotalSize(contentRange: String, expectedPrefix: String) -> Int? {
        guard contentRange.lowercased().hasPrefix(expectedPrefix.lowercased()) else { return nil }
        return Int(contentRange.dropFirst(expectedPrefix.count))
    }

    private static func isValidAudioInit(_ data: Data, codec: BilibiliAudioStream.Codec) -> Bool {
        let prefix = data.prefix(4096)
        guard prefix.count >= 16 else { return false }
        let ascii = String(bytes: prefix, encoding: .isoLatin1) ?? ""
        let header = ascii.components(separatedBy: "moof").first ?? ascii
        guard header.count >= 8 else { return false }
        let ftyp = String(header.dropFirst(4).prefix(4))
        guard ftyp == "ftyp",
              header.contains("moov"),
              header.contains("soun"),
              !header.contains("vide"),
              !header.contains("enca"),
              !header.contains("pssh") else { return false }
        switch codec {
        case .aac: return header.contains("mp4a")
        case .flac: return header.contains("fLaC")
        case .dolby: return header.contains("ec-3") || header.contains("ac-3")
        }
    }

    // MARK: - iPhone gRPC PlayViewUnite (Pure Swift Protobuf)

    private struct IPhoneAudioTrack {
        let id: Int
        let size: Int
        let urls: [String]
    }

    private func fetchIPhoneAudioTracks(bvid: String, cid: String, aid: String?, durationMS: Int) async -> [IPhoneAudioTrack] {
        let avString: String?
        if let aid, let valid = BilibiliValidators.numberID(aid) {
            avString = valid
        } else if let view = try? await videoView(bvid: bvid), let valid = BilibiliValidators.numberID(view["aid"]) {
            avString = valid
        } else {
            avString = nil
        }
        guard let avString, let avNum = UInt64(avString), let cidNum = UInt64(cid),
              let url = URL(string: BilibiliConstants.grpcPlayViewUnite) else { return [] }

        let vod = ProtobufLite.encodeMessage([
            (1, .varint(avNum)), (2, .varint(cidNum)), (3, .varint(80)),
            (5, .varint(4048)), (7, .varint(2)), (8, .varint(1))
        ])
        let reqMsg = ProtobufLite.encodeMessage([
            (1, .bytes(vod)), (2, .string("main.ugc-video-detail.0.0"))
        ])
        var body = Data(count: 5 + reqMsg.count)
        let len = UInt32(reqMsg.count).bigEndian
        withUnsafeBytes(of: len) { body.replaceSubrange(1..<5, with: $0) }
        body.replaceSubrange(5..<(5 + reqMsg.count), with: reqMsg)

        let metadata = ProtobufLite.encodeMessage([
            (2, .string("iphone")), (3, .string("phone")), (7, .string("ios"))
        ])

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 3.8
        request.httpBody = body
        request.setValue("Coda/1 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("identity", forHTTPHeaderField: "grpc-accept-encoding")
        request.setValue(metadata.base64EncodedString(), forHTTPHeaderField: "x-bili-metadata-bin")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              (http.value(forHTTPHeaderField: "grpc-status") ?? "0") == "0",
              (http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/grpc") ?? false),
              data.count >= 5, data.count <= 1_048_576, data[0] == 0 else {
            return []
        }

        let frameLen = Int(data[1]) << 24 | Int(data[2]) << 16 | Int(data[3]) << 8 | Int(data[4])
        guard frameLen == data.count - 5 else { return [] }

        var tracks: [IPhoneAudioTrack] = []
        var parsedDuration = 0
        ProtobufLite.parse(data.dropFirst(5)) { key, value in
            guard key == 1, case .bytes(let info) = value else { return }
            ProtobufLite.parse(info) { field, inner in
                if field == 3, case .varint(let d) = inner {
                    parsedDuration = Int(d)
                } else if field == 6, case .bytes(let audioData) = inner, tracks.count < 12 {
                    var id = 0
                    var size = 0
                    var urls: [String] = []
                    ProtobufLite.parse(audioData) { tag, v in
                        if tag == 1, case .varint(let n) = v { id = Int(n) }
                        else if tag == 7, case .varint(let n) = v { size = Int(n) }
                        else if (tag == 2 || tag == 3), case .bytes(let b) = v, b.count <= 16384, urls.count < 4,
                                let s = String(data: b, encoding: .utf8) {
                            urls.append(s)
                        }
                    }
                    if id > 0 && size >= 4096 {
                        tracks.append(IPhoneAudioTrack(id: id, size: size, urls: urls))
                    }
                }
            }
        }
        return parsedDuration == durationMS ? tracks : []
    }
}

// MARK: - Minimal Protobuf Wire Codec

private enum ProtobufLite {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
        case string(String)
    }

    static func encodeVarint(_ value: UInt64) -> Data {
        var n = value
        var out = Data()
        while n >= 0x80 {
            out.append(UInt8((n & 0x7F) | 0x80))
            n >>= 7
        }
        out.append(UInt8(n))
        return out
    }

    static func encodeMessage(_ fields: [(UInt64, Value)]) -> Data {
        var out = Data()
        for (key, value) in fields {
            switch value {
            case .varint(let n):
                out.append(encodeVarint(key << 3))
                out.append(encodeVarint(n))
            case .bytes(let data):
                out.append(encodeVarint((key << 3) | 2))
                out.append(encodeVarint(UInt64(data.count)))
                out.append(data)
            case .string(let s):
                let data = Data(s.utf8)
                out.append(encodeVarint((key << 3) | 2))
                out.append(encodeVarint(UInt64(data.count)))
                out.append(data)
            }
        }
        return out
    }

    static func parse(_ slice: Data, visit: (UInt64, Value) -> Void) {
        let bytes = Array(slice)
        var at = 0
        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while at < bytes.count && shift < 64 {
                let b = bytes[at]
                at += 1
                result |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        while at < bytes.count {
            guard let tag = readVarint() else { return }
            let key = tag >> 3
            let wire = tag & 7
            guard key > 0 else { return }
            switch wire {
            case 0:
                guard let v = readVarint() else { return }
                visit(key, .varint(v))
            case 1:
                guard at + 8 <= bytes.count else { return }
                at += 8
            case 2:
                guard let len = readVarint(), len <= UInt64(bytes.count - at) else { return }
                let sub = Data(bytes[at..<(at + Int(len))])
                at += Int(len)
                visit(key, .bytes(sub))
            case 5:
                guard at + 4 <= bytes.count else { return }
                at += 4
            default:
                return
            }
        }
    }
}

// MARK: - Fragmented MP4 AAC → ADTS Remuxer (Port of adts.ts)

private enum BilibiliADTSConverter {
    static let maxBytes = 16 * 1024 * 1024

    struct Layout {
        let fragments: Int
        let track: UInt32
        let rate: UInt32
        let step: UInt32
        let sampleRateIndex: Int
        let channels: Int
    }

    private struct MP4Box {
        let name: String
        let offset: Int
        let body: [UInt8]
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32? {
        guard i >= 0, i + 4 <= b.count else { return nil }
        return (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    private static func boxes(_ b: [UInt8], prefix: Bool = false) -> [MP4Box]? {
        var rows: [MP4Box] = []
        var i = 0
        while i < b.count {
            if prefix && i + 8 > b.count { break }
            guard let n32 = u32(b, i), n32 >= 8, rows.count < 1024 else { return nil }
            let n = Int(n32)
            if prefix && i + n > b.count { break }
            guard i + n <= b.count else { return nil }
            let name = String(bytes: b[(i + 4)..<(i + 8)], encoding: .isoLatin1) ?? ""
            rows.append(MP4Box(name: name, offset: i, body: Array(b[(i + 8)..<(i + n)])))
            i += n
        }
        return rows
    }

    private static func one(_ b: [UInt8], _ name: String) -> [UInt8]? {
        guard let all = boxes(b) else { return nil }
        let matches = all.filter { $0.name == name }
        return matches.count == 1 ? matches[0].body : nil
    }

    private static func descriptor(_ b: [UInt8], _ start: Int, tag: UInt8) -> [UInt8]? {
        var i = start
        guard i < b.count, b[i] == tag else { return nil }
        i += 1
        var len = 0
        for _ in 0..<4 {
            guard i < b.count else { return nil }
            let v = b[i]
            i += 1
            len = len * 128 + Int(v & 0x7F)
            if v < 0x80 {
                guard i + len <= b.count else { return nil }
                return Array(b[i..<(i + len)])
            }
        }
        return nil
    }

    static func detectAppleLayout(_ data: Data) -> Layout? {
        let head = Array(data.prefix(4096))
        guard let top = boxes(head, prefix: true),
              let moov = top.first(where: { $0.name == "moov" })?.body,
              let sidx = top.first(where: { $0.name == "sidx" })?.body,
              !sidx.isEmpty, sidx[0] <= 1 else { return nil }
        let pos = sidx[0] != 0 ? 28 : 20
        guard let fragRaw = u32(sidx, pos) else { return nil }
        let fragments = Int(fragRaw & 0xFFFF)
        guard fragments > 1, sidx.count == pos + 4 + fragments * 12 else { return nil }

        guard let trak = one(moov, "trak"),
              let mdia = one(trak, "mdia"),
              let minf = one(mdia, "minf"),
              let stbl = one(minf, "stbl"),
              let sgpd = one(stbl, "sgpd"),
              u32(sgpd, 4) == 0x726F6C6C, // 'roll'
              let edts = one(trak, "edts"),
              let elst = one(edts, "elst"),
              u32(elst, 0) == 0, u32(elst, 4) == 1, u32(elst, 12) == 0, u32(elst, 16) == 65536,
              let mvex = one(moov, "mvex"),
              let trex = one(mvex, "trex"),
              let track = u32(trex, 4),
              let step = u32(trex, 12),
              let mdhd = one(mdia, "mdhd"),
              !mdhd.isEmpty, mdhd[0] <= 1,
              track == u32(sidx, 4),
              let rate = u32(mdhd, mdhd[0] != 0 ? 20 : 12),
              let stsd = one(stbl, "stsd"),
              u32(stsd, 4) == 1,
              stsd.count > 8,
              let sample = one(Array(stsd.dropFirst(8)), "mp4a"),
              sample.count > 28,
              let esds = one(Array(sample.dropFirst(28)), "esds"),
              let es = descriptor(esds, 4, tag: 3),
              es.count > 3, (es[2] & 0xE0) == 0,
              let dec = descriptor(es, 3, tag: 4),
              dec.count > 13, dec[0] == 0x40, dec[1] == 0x15,
              let asc = descriptor(dec, 13, tag: 5),
              asc.count >= 2 else { return nil }

        let rates: [UInt32] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let type = Int(asc[0] >> 3)
        let index = Int((asc[0] & 7) << 1 | (asc[1] >> 7))
        let channels = Int((asc[1] >> 3) & 15)
        guard index < rates.count, channels == 1 || channels == 2 else { return nil }

        if type == 5 {
            guard asc.count >= 4 else { return nil }
            let output = Int((asc[1] & 7) << 1 | (asc[2] >> 7))
            guard output < rates.count,
                  ((asc[2] >> 2) & 31) == 2, (asc[2] & 3) == 0,
                  rates[output] == 2 * rates[index],
                  rates[output] == rate, step == 2048 else { return nil }
        } else {
            guard type == 2, (asc[1] & 7) == 0, rates[index] == rate, step == 1024 else { return nil }
        }
        return Layout(fragments: fragments, track: track, rate: rate, step: step, sampleRateIndex: index, channels: channels)
    }

    static func convertToADTS(_ input: Data, expectedDurationMS: Int) -> (audio: Data, durationMS: Int)? {
        guard input.count <= maxBytes, let layout = detectAppleLayout(input) else { return nil }
        let bytes = Array(input)
        guard let top = boxes(bytes) else { return nil }

        var out = Data()
        out.reserveCapacity(input.count + 32768)
        var ticks: UInt64 = 0
        var packets = 0
        var count = 0
        var k = 0
        while k < top.count {
            let m = top[k]
            if m.name != "moof" {
                if m.name == "mdat" { return nil }
                k += 1
                continue
            }
            guard let traf = one(m.body, "traf"),
                  let tfhd = one(traf, "tfhd"),
                  let tfdt = one(traf, "tfdt"),
                  let trun = one(traf, "trun"),
                  let flags = u32(trun, 0),
                  let sampleCount = u32(trun, 4),
                  let dataOffset = u32(trun, 8),
                  u32(tfhd, 0) == 0x20000,
                  u32(tfhd, 4) == layout.track,
                  (flags == 0x201 || flags == 0x301),
                  let tfdtVer = u32(tfdt, 0),
                  (tfdtVer == 0 || (tfdtVer == 0x0100_0000 && u32(tfdt, 4) == 0)),
                  let tfdtLow = u32(tfdt, tfdt.count - 4),
                  UInt64(tfdtLow) == ticks,
                  k + 1 < top.count else { return nil }

            let mdat = top[k + 1]
            k += 2
            guard mdat.name == "mdat",
                  m.offset + Int(dataOffset) == mdat.offset + 8 else { return nil }

            let n = Int(sampleCount)
            packets += n
            count += 1
            guard n > 0, packets <= 65536, count <= layout.fragments else { return nil }

            var src = 0
            var pos = 12
            for i in 0..<n {
                var delta = layout.step
                if flags == 0x301 {
                    guard let d = u32(trun, pos) else { return nil }
                    pos += 4
                    guard d == layout.step || (count == layout.fragments && i == n - 1 && d > 0 && d <= layout.step) else { return nil }
                    delta = d
                }
                ticks += UInt64(delta)
                guard let size32 = u32(trun, pos) else { return nil }
                pos += 4
                let size = Int(size32)
                let frameLen = size + 7
                guard size > 0, frameLen < 8192, src + size <= mdat.body.count else { return nil }

                let idx = layout.sampleRateIndex
                let ch = layout.channels
                let header: [UInt8] = [
                    0xFF, 0xF1,
                    UInt8(0x40 | (idx << 2) | (ch >> 2)),
                    UInt8(((ch & 3) << 6) | (frameLen >> 11)),
                    UInt8((frameLen >> 3) & 0xFF),
                    UInt8(((frameLen & 7) << 5) | 0x1F),
                    0xFC
                ]
                out.append(contentsOf: header)
                out.append(contentsOf: mdat.body[src..<(src + size)])
                src += size
            }
            guard pos == trun.count, src == mdat.body.count else { return nil }
        }

        let durationMS = Int((Double(ticks) * 1000.0 / Double(layout.rate)).rounded())
        guard count == layout.fragments, durationMS > 0, abs(durationMS - expectedDurationMS) < 1500 else { return nil }
        return (out, durationMS)
    }
}
