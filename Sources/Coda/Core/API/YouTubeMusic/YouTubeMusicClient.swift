import CryptoKit
import Foundation
import os

// Pure-Swift InnerTube HTTP client for YouTube Music.
// Uses URLSession (ephemeral, cookies disabled) + CryptoKit (SHA1 SAPISIDHASH, SHA256 accountKey).
// ZERO JavaScriptCore, ZERO WebKit.

struct YouTubeMusicSession: Sendable, Equatable {
    static let pairs: [(api: String, sid: String)] = [
        ("SAPISID", "SID"),
        ("__Secure-3PAPISID", "__Secure-3PSID"),
        ("__Secure-1PAPISID", "__Secure-1PSID")
    ]
    static let allowedCookies: Set<String> = [
        "SAPISID", "SID", "__Secure-3PAPISID", "__Secure-3PSID",
        "__Secure-1PAPISID", "__Secure-1PSID",
        "HSID", "SSID", "APISID", "LOGIN_INFO", "SIDCC",
        "__Secure-1PSIDCC", "__Secure-3PSIDCC", "__Secure-1PSIDTS", "__Secure-3PSIDTS"
    ]

    var userID: String
    var pairName: String
    var secret: String
    var sid: String
    var cookieHeader: String
    var cookies: [String: String]
    var authUser: String
    var visitor: String
    var parentDomain: Bool
    var premium: Bool?
    var rawCredentials: [String: String]

    var fingerprint: String {
        let basis = "\(userID)|\(pairName)|\(secret)|\(sid)|\(authUser)"
        return String(YouTubeMusicParser.sha256Hex(basis).prefix(16))
    }

    static func isSafeCookieValue(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 4096 else { return false }
        return value.unicodeScalars.allSatisfy { s in
            s.value >= 0x21 && s.value <= 0x7E && s != "\"" && s != "," && s != ";" && s != "\\"
        }
    }

    static func sanitizeVisitor(_ value: String?) -> String {
        guard let value, !value.isEmpty, value.utf8.count <= 2048 else { return "" }
        let ok = value.unicodeScalars.allSatisfy { s in
            ("A"..."Z").contains(s) || ("a"..."z").contains(s) || ("0"..."9").contains(s)
                || s == "_" || s == "." || s == "%" || s == "+" || s == "=" || s == "/" || s == "-"
        }
        return ok ? value : ""
    }

    /// Parses credentials from Keychain (both legacy plugin format `{kind, pair, api, sid, companions, ...}`
    /// and direct cookie-key / `cookie` header format).
    static func parse(credentials: [String: String], fallbackUserID: String = "", requireUserID: Bool = false) -> YouTubeMusicSession? {
        let userID = !(credentials["userid"] ?? "").isEmpty ? (credentials["userid"] ?? "") : fallbackUserID
        if requireUserID && userID.isEmpty { return nil }
        let authUser = credentials["authUser"] ?? "0"
        guard authUser.count == 1, let first = authUser.first, first >= "0", first <= "9" else { return nil }

        var cookieMap: [String: String] = [:]

        // 1. Raw `cookie` header string if provided.
        if let rawCookie = credentials["cookie"], !rawCookie.isEmpty {
            for (k, v) in parseCookieHeaderPairs(rawCookie) where allowedCookies.contains(k) && isSafeCookieValue(v) {
                cookieMap[k] = v
            }
        }

        // 2. Direct flat cookie keys in credentials dictionary.
        for name in allowedCookies {
            if let v = credentials[name], isSafeCookieValue(v) {
                cookieMap[name] = v
            }
        }

        // 3. Plugin format (`pair`, `api`, `sid`, `companions`).
        var chosenPair: (api: String, sid: String)?
        if let apiVal = credentials["api"], let sidVal = credentials["sid"],
           isSafeCookieValue(apiVal), isSafeCookieValue(sidVal) {
            let pairKey = credentials["pair"] ?? "__Secure-3PAPISID"
            if let matched = pairs.first(where: { $0.api == pairKey }) {
                chosenPair = matched
                cookieMap[matched.api] = apiVal
                cookieMap[matched.sid] = sidVal
            }
        }
        if let companionsJSON = credentials["companions"], !companionsJSON.isEmpty,
           companionsJSON.utf8.count <= 16384,
           let data = companionsJSON.data(using: .utf8),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for (k, rawV) in dict {
                if let v = rawV as? String, allowedCookies.contains(k), isSafeCookieValue(v), cookieMap[k] == nil {
                    cookieMap[k] = v
                }
            }
        }

        // Pick primary auth pair if not already determined by plugin format.
        if chosenPair == nil {
            chosenPair = pairs.first(where: { cookieMap[$0.api] != nil && cookieMap[$0.sid] != nil })
        }
        guard let pair = chosenPair, let secret = cookieMap[pair.api], let sid = cookieMap[pair.sid] else {
            return nil
        }

        var parts = ["\(pair.api)=\(secret)", "\(pair.sid)=\(sid)"]
        for key in cookieMap.keys.sorted() where key != pair.api && key != pair.sid {
            if let v = cookieMap[key] { parts.append("\(key)=\(v)") }
        }
        let cookieHeader = parts.joined(separator: "; ")
        guard cookieHeader.utf8.count <= 16384 else { return nil }

        let parentDomain = credentials["cookieScope"] == "youtube.com"
            || credentials["cookieScope"] == nil && (credentials["cookie"] != nil || credentials["SAPISID"] != nil)

        return YouTubeMusicSession(
            userID: userID,
            pairName: pair.api,
            secret: secret,
            sid: sid,
            cookieHeader: cookieHeader,
            cookies: cookieMap,
            authUser: authUser,
            visitor: sanitizeVisitor(credentials["visitor"]),
            parentDomain: parentDomain,
            premium: nil,
            rawCredentials: credentials
        )
    }

    /// Parses raw pasted Cookie header text or JSON cookie export into canonical Coda credentials.
    static func credentials(fromCookieInput rawInput: String, authUser: Int = 0) -> [String: String]? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (0...9).contains(authUser) else { return nil }

        var extracted: [String: String] = [:]
        var isParentDomain = true

        // Support JSON array export (e.g. Cookie-Editor / EditThisCookie).
        if trimmed.hasPrefix("["), let data = trimmed.data(using: .utf8),
           let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            var musicOnly = false
            for item in array {
                let domain = (item["domain"] as? String ?? "").lowercased()
                if !domain.isEmpty && !domain.hasSuffix("youtube.com") { continue }
                guard let name = item["name"] as? String, let value = item["value"] as? String,
                      allowedCookies.contains(name), isSafeCookieValue(value) else { continue }
                extracted[name] = value
                if domain == "music.youtube.com" || domain == ".music.youtube.com" { musicOnly = true }
            }
            if musicOnly && !array.contains(where: { (($0["domain"] as? String ?? "").lowercased()).hasSuffix(".youtube.com") && !(($0["domain"] as? String ?? "").lowercased()).contains("music.") }) {
                isParentDomain = false
            }
        } else {
            // Raw Cookie header string (with optional "Cookie:" prefix, semicolons or newlines).
            for (k, v) in parseCookieHeaderPairs(trimmed) where allowedCookies.contains(k) && isSafeCookieValue(v) {
                extracted[k] = v
            }
        }

        guard let pair = pairs.first(where: { extracted[$0.api] != nil && extracted[$0.sid] != nil }),
              let apiVal = extracted[pair.api],
              let sidVal = extracted[pair.sid] else {
            return nil
        }

        var creds: [String: String] = [
            "kind": "cookie",
            "pair": pair.api,
            "api": apiVal,
            "sid": sidVal,
            "authUser": String(authUser)
        ]
        if isParentDomain {
            creds["cookieScope"] = "youtube.com"
        }
        var companions: [String: String] = [:]
        for (k, v) in extracted where k != pair.api && k != pair.sid {
            companions[k] = v
        }
        if !companions.isEmpty,
           let json = try? JSONSerialization.data(withJSONObject: companions, options: [.sortedKeys]),
           let str = String(data: json, encoding: .utf8) {
            creds["companions"] = str
        }
        return parse(credentials: creds) != nil ? creds : nil
    }

    private static func parseCookieHeaderPairs(_ text: String) -> [(String, String)] {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var results: [(String, String)] = []
        let tokens = cleaned.components(separatedBy: CharacterSet(charactersIn: ";\r\n"))
        for token in tokens {
            let part = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = part.firstIndex(of: "=") else { continue }
            let name = String(part[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !value.isEmpty {
                results.append((name, value))
            }
        }
        return results
    }

    func authorizationHeader(for origin: String) -> String {
        let ts = Int(Date().timeIntervalSince1970)
        func hash(_ value: String) -> String {
            let digest = Insecure.SHA1.hash(data: Data("\(ts) \(value) \(origin)".utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        var headers = ["SAPISIDHASH \(ts)_\(hash(secret))"]
        if let v1 = cookies["__Secure-1PAPISID"] {
            headers.append("SAPISID1PHASH \(ts)_\(hash(v1))")
        }
        if let v3 = cookies["__Secure-3PAPISID"] {
            headers.append("SAPISID3PHASH \(ts)_\(hash(v3))")
        }
        return headers.joined(separator: " ")
    }
}

/// Synchronously shared between `YouTubeMusicPlatform` (@MainActor) and `YouTubeMusicClient` (actor)
/// so session restore/adopt/clear never race with in-flight API requests.
final class YouTubeMusicSessionStore: Sendable {
    struct State: Sendable {
        var session: YouTubeMusicSession? = nil
        var generation: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var session: YouTubeMusicSession? {
        lock.withLock { $0.session }
    }

    var fingerprint: String? {
        lock.withLock { $0.session?.fingerprint }
    }

    func snapshot() -> (session: YouTubeMusicSession?, generation: UInt64) {
        lock.withLock { ($0.session, $0.generation) }
    }

    func replace(_ next: YouTubeMusicSession?) {
        lock.withLock { state in
            if state.session != next {
                state.session = next
                state.generation &+= 1
            }
        }
    }

    func updatePremium(_ isPremium: Bool) {
        lock.withLock { state in
            state.session?.premium = isPremium
        }
    }

    func updateVisitor(_ visitor: String) {
        guard !visitor.isEmpty else { return }
        lock.withLock { state in
            state.session?.visitor = visitor
        }
    }
}

actor YouTubeMusicClient {
    static let musicOrigin = "https://music.youtube.com"
    static let webOrigin = "https://www.youtube.com"
    static let guestAPI = "https://youtubei.googleapis.com"
    static let defaultMusicVersion = "1.20260707.12.00"
    static let defaultWebVersion = "2.20260708.00.00"
    static let androidMusicVersion = "7.21.50"

    private static let maxCacheEntries = 12
    private static let maxCacheBytes = 3 * 1024 * 1024
    private static let maxSingleCacheEntryBytes = 1024 * 1024

    private struct CacheEntry {
        /// Compact UTF-8 JSON bytes instead of expanded `[String: Any]` dictionaries.
        let rawData: Data
        let until: Date
    }

    private let http: URLSession
    private let sessionStore: YouTubeMusicSessionStore
    private var observedGeneration: UInt64
    private var visitorData: String = ""
    private var responseCache: [String: CacheEntry] = [:]
    private var playerHints: [String: (params: String, until: Date)] = [:]
    private var nextSlot: Date = .distantPast
    private var pausedUntil: Date = .distantPast

    init(sessionStore: YouTubeMusicSessionStore = .init()) {
        self.http = NativePlatformHTTP.makeEphemeralSession(
            requestTimeout: 12, resourceTimeout: 20
        )
        self.sessionStore = sessionStore
        let snap = sessionStore.snapshot()
        self.observedGeneration = snap.generation
        self.visitorData = snap.session?.visitor ?? ""
    }

    init(session: YouTubeMusicSession?) {
        let store = YouTubeMusicSessionStore()
        store.replace(session)
        self.http = NativePlatformHTTP.makeEphemeralSession(
            requestTimeout: 12, resourceTimeout: 20
        )
        self.sessionStore = store
        let snap = store.snapshot()
        self.observedGeneration = snap.generation
        self.visitorData = snap.session?.visitor ?? ""
    }

    deinit {
        http.finishTasksAndInvalidate()
    }

    private var language: String {
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.lowercased().hasPrefix("zh") {
            let upper = preferred.uppercased()
            return (upper.contains("HANT") || upper.contains("TW") || upper.contains("HK")) ? "zh-TW" : "zh-CN"
        }
        return "en"
    }

    @discardableResult
    private func syncSessionIfNeeded() -> YouTubeMusicSession? {
        let snap = sessionStore.snapshot()
        if snap.generation != observedGeneration {
            observedGeneration = snap.generation
            visitorData = snap.session?.visitor ?? ""
            invalidateCaches()
        }
        return snap.session
    }

    func setSession(_ next: YouTubeMusicSession?) {
        sessionStore.replace(next)
        _ = syncSessionIfNeeded()
    }

    func currentSession() -> YouTubeMusicSession? {
        syncSessionIfNeeded()
    }

    func cachedPremium() -> Bool? {
        syncSessionIfNeeded()?.premium
    }

    func updatePremium(_ isPremium: Bool) {
        sessionStore.updatePremium(isPremium)
    }

    func invalidateCaches() {
        responseCache.removeAll()
        playerHints.removeAll()
    }

    // MARK: - Core InnerTube Transport

    enum ClientKind {
        case webRemix
        case web
        case androidMusic
    }

    func post(path: String, body: [String: Any], clientKind: ClientKind = .webRemix,
              write: Bool = false, cursor: String? = nil,
              overrideSession: YouTubeMusicSession? = nil) async throws -> [String: Any] {
        try await postRaw(
            path: path,
            body: body,
            clientKind: clientKind,
            write: write,
            cursor: cursor,
            overrideSession: overrideSession
        ).json
    }

    private func postRaw(path: String, body: [String: Any], clientKind: ClientKind = .webRemix,
                         write: Bool = false, cursor: String? = nil,
                         overrideSession: YouTubeMusicSession? = nil) async throws -> (rawData: Data, json: [String: Any]) {
        try Task.checkCancellation()
        let isOverride = overrideSession != nil
        let effectiveSession = overrideSession ?? syncSessionIfNeeded()
        let activeSession = clientKind == .androidMusic ? nil : effectiveSession
        let isWeb = clientKind == .web
        let isTimed = clientKind == .androidMusic
        let useParent = isWeb && (activeSession?.parentDomain == true)
        let targetOrigin: String
        if activeSession == nil || isTimed {
            targetOrigin = Self.guestAPI
        } else if useParent {
            targetOrigin = Self.webOrigin
        } else {
            targetOrigin = Self.musicOrigin
        }

        let clientName: String
        let clientVersion: String
        let clientHeaderID: String
        switch clientKind {
        case .webRemix:
            clientName = "WEB_REMIX"
            clientVersion = Self.defaultMusicVersion
            clientHeaderID = "67"
        case .web:
            clientName = "WEB"
            clientVersion = Self.defaultWebVersion
            clientHeaderID = "1"
        case .androidMusic:
            clientName = "ANDROID_MUSIC"
            clientVersion = Self.androidMusicVersion
            clientHeaderID = "21"
        }

        let activeVisitor = isOverride ? (overrideSession?.visitor ?? "") : visitorData
        var clientContext: [String: Any] = [
            "clientName": clientName,
            "clientVersion": clientVersion,
            "hl": language
        ]
        if isTimed {
            clientContext["osName"] = "Android"
            clientContext["osVersion"] = "14"
            clientContext["androidSdkVersion"] = 34
        } else if !activeVisitor.isEmpty && !isWeb {
            clientContext["visitorData"] = activeVisitor
        }

        var payload = body
        var context: [String: Any] = ["client": clientContext]
        if activeSession != nil && !isTimed {
            context["user"] = [String: Any]()
        }
        payload["context"] = context

        guard var components = URLComponents(string: "\(targetOrigin)/youtubei/v1/\(path)") else {
            throw ProviderRequestError.unknown("Invalid YouTube Music URL")
        }
        var queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        if let cursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "ctoken", value: cursor))
            queryItems.append(URLQueryItem(name: "continuation", value: cursor))
        }
        components.queryItems = queryItems
        if let encodedQuery = components.percentEncodedQuery, encodedQuery.contains("+") {
            components.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else {
            throw ProviderRequestError.unknown("Invalid YouTube Music URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientHeaderID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if isTimed {
            request.setValue("com.google.android.apps.youtube.music/\(Self.androidMusicVersion) (Linux; U; Android 14)", forHTTPHeaderField: "User-Agent")
        } else if !activeVisitor.isEmpty && !isWeb {
            request.setValue(activeVisitor, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        let site = isWeb ? Self.webOrigin : Self.musicOrigin
        request.setValue(site, forHTTPHeaderField: "Origin")
        let sendsAuth = activeSession != nil && !isTimed && (!isWeb || activeSession!.parentDomain)
        if sendsAuth, let activeSession {
            request.setValue(activeSession.authorizationHeader(for: site), forHTTPHeaderField: "Authorization")
            request.setValue(activeSession.cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue(activeSession.authUser, forHTTPHeaderField: "X-Goog-AuthUser")
            request.setValue(site, forHTTPHeaderField: "X-Origin")
            request.setValue("1", forHTTPHeaderField: "X-Goog-Api-Format-Version")
            request.setValue("\(site)/", forHTTPHeaderField: "Referer")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data = try await sendWithThrottle(request, allowRetry: !write && !isWeb)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], !json.isEmpty else {
            throw ProviderRequestError.decoding("Invalid JSON from YouTube Music")
        }

        if let err = json["error"] as? [String: Any] {
            let statusName = YouTubeMusicParser.str(err["status"])
            let code = YouTubeMusicParser.positive(err["code"]) ?? 0
            if statusName == "UNAUTHENTICATED" || code == 401 {
                throw ProviderRequestError.needLogin
            }
            let message = YouTubeMusicParser.str(err["message"])
            throw ProviderRequestError.httpStatus(code > 0 ? code : 400, message)
        }

        // Never treat a signed-out guest response as a valid signed-in result (except player refusals).
        let isPlayerRefusal = path == "player"
            && !YouTubeMusicParser.str((json["playabilityStatus"] as? [String: Any])?["status"]).isEmpty
            && YouTubeMusicParser.str((json["playabilityStatus"] as? [String: Any])?["status"]) != "OK"
        if sendsAuth && !isPlayerRefusal {
            let logged = YouTubeMusicParser.signedIn(json)
            if isWeb ? (logged != true) : (logged == false) {
                throw ProviderRequestError.needLogin
            }
        }

        // Update visitor data & player hints on active-session read responses only.
        if !isOverride {
            if !isTimed && !isWeb, let ctx = json["responseContext"] as? [String: Any] {
                let v = YouTubeMusicSession.sanitizeVisitor(ctx["visitorData"] as? String)
                if !v.isEmpty {
                    visitorData = v
                    sessionStore.updateVisitor(v)
                }
            }
            if !isTimed && ["search", "music/get_queue", "next", "browse"].contains(path) {
                rememberHints(from: json)
            }
        }

        if YouTubeMusicParser.rows(json["alerts"]).contains(where: {
            YouTubeMusicParser.str(($0["alertRenderer"] as? [String: Any])?["type"]) == "ERROR"
        }) {
            throw ProviderRequestError.unknown(write
                ? providerLocalized("YouTube Music 操作失败", "YouTube Music write failed")
                : providerLocalized("内容不存在或暂不可用", "Content unavailable"))
        }
        return (data, json)
    }

    private func sendWithThrottle(_ request: URLRequest, allowRetry: Bool) async throws -> Data {
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let now = Date()
            if pausedUntil > now {
                throw ProviderRequestError.httpStatus(429, providerLocalized("请求过于频繁，请稍后再试", "Rate limited"))
            }
            // Reserve the slot BEFORE suspending so concurrent tasks serialize cleanly across actor reentrancy.
            let slot = max(now, nextSlot)
            nextSlot = slot.addingTimeInterval(0.08)
            let delay = slot.timeIntervalSince(now)
            if delay > 0 {
                try await Task.sleep(nanoseconds: UInt64(min(delay, 2.0) * 1_000_000_000))
            }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await http.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                if allowRetry && attempt == 0 {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
                throw ProviderRequestError.network
            }

            guard let httpRes = response as? HTTPURLResponse else {
                throw ProviderRequestError.network
            }
            if (200..<300).contains(httpRes.statusCode) {
                return data
            }
            if httpRes.statusCode == 401 {
                throw ProviderRequestError.needLogin
            }
            if httpRes.statusCode == 429 {
                let retryAfter = httpRes.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 30
                pausedUntil = Date().addingTimeInterval(max(1, min(retryAfter, 120)))
                throw ProviderRequestError.httpStatus(429, providerLocalized("请求过于频繁", "Rate limited"))
            }
            if allowRetry && attempt == 0 && httpRes.statusCode >= 500 {
                try await Task.sleep(nanoseconds: 400_000_000)
                continue
            }
            throw ProviderRequestError.httpStatus(httpRes.statusCode, "")
        }
        throw ProviderRequestError.network
    }

    private func rememberHints(from data: [String: Any]) {
        let now = Date()
        let until = now.addingTimeInterval(120)
        let renderers: Set<String> = ["musicResponsiveListItemRenderer", "musicTwoRowItemRenderer", "playlistPanelVideoRenderer"]
        for row in YouTubeMusicParser.findAll(data, keys: renderers) {
            let flex0 = YouTubeMusicParser.rows(row["flexColumns"]).first
                .flatMap { ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] }
            let heading = flex0 ?? (row["title"] as? [String: Any])
            let primary = ((row["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any])
                ?? (YouTubeMusicParser.rows(heading?["runs"]).first.flatMap { ($0["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any] })
            let overlayBtn = ((row["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any])
                .flatMap { ($0["content"] as? [String: Any])?["musicPlayButtonRenderer"] as? [String: Any] }
            let overlay = (overlayBtn?["playNavigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
            let vid = YouTubeMusicParser.videoID(
                (row["playlistItemData"] as? [String: Any])?["videoId"]
                ?? row["videoId"] ?? primary?["videoId"] ?? overlay?["videoId"]
            )
            guard !vid.isEmpty else { continue }
            for watch in [overlay, primary].compactMap({ $0 }) {
                if YouTubeMusicParser.str(watch["videoId"]) == vid,
                   let params = watch["playerParams"] as? String, !params.isEmpty, params.count <= 1024 {
                    playerHints[vid] = (params, until)
                    if playerHints.count > 96 {
                        playerHints = playerHints.filter { $0.value.until > now }
                        while playerHints.count > 96,
                              let oldest = playerHints.min(by: { $0.value.until < $1.value.until })?.key {
                            playerHints.removeValue(forKey: oldest)
                        }
                    }
                    break
                }
            }
        }
    }

    private func hint(for videoID: String) -> String? {
        guard let entry = playerHints[videoID] else { return nil }
        if entry.until > Date() { return entry.params }
        playerHints.removeValue(forKey: videoID)
        return nil
    }

    // MARK: - Cached Reads & Writes

    private func trimResponseCacheBudget() {
        var totalBytes = responseCache.values.reduce(0) { $0 + $1.rawData.count }
        guard responseCache.count > Self.maxCacheEntries || totalBytes > Self.maxCacheBytes else { return }
        let sortedKeys = responseCache.sorted { $0.value.until < $1.value.until }.map(\.key)
        for key in sortedKeys {
            guard responseCache.count > Self.maxCacheEntries || totalBytes > Self.maxCacheBytes else { break }
            if let removed = responseCache.removeValue(forKey: key) {
                totalBytes -= removed.rawData.count
            }
        }
    }

    func read(path: String, body: [String: Any], ttl: TimeInterval = 45,
              fresh: Bool = false, cursor: String? = nil, clientKind: ClientKind = .webRemix) async throws -> [String: Any] {
        _ = syncSessionIfNeeded()
        let keyData = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
        let key = "\(clientKind)|\(path)|\(cursor ?? "")|\(String(decoding: keyData, as: UTF8.self))"
        if !fresh, ttl > 0, let cached = responseCache[key], cached.until > Date(),
           let decoded = (try? JSONSerialization.jsonObject(with: cached.rawData)) as? [String: Any] {
            return decoded
        }
        let (rawData, json) = try await postRaw(path: path, body: body, clientKind: clientKind, write: false, cursor: cursor)
        if ttl > 0, rawData.count <= Self.maxSingleCacheEntryBytes {
            let now = Date()
            if responseCache.count >= Self.maxCacheEntries {
                responseCache = responseCache.filter { $0.value.until > now }
            }
            responseCache[key] = CacheEntry(rawData: rawData, until: now.addingTimeInterval(ttl))
            trimResponseCacheBudget()
        }
        return json
    }

    func browse(_ browseID: String, params: String? = nil, ttl: TimeInterval = 45,
                fresh: Bool = false, clientKind: ClientKind = .webRemix) async throws -> [String: Any] {
        var body: [String: Any] = ["browseId": browseID]
        if let params, !params.isEmpty { body["params"] = params }
        return try await read(path: "browse", body: body, ttl: ttl, fresh: fresh, clientKind: clientKind)
    }

    func write(path: String, body: [String: Any]) async throws -> [String: Any] {
        guard syncSessionIfNeeded() != nil else { throw ProviderRequestError.needLogin }
        defer { invalidateCaches() }
        let data = try await post(path: path, body: body, clientKind: .webRemix, write: true)
        let status = YouTubeMusicParser.str(data["status"])
        if !status.isEmpty && status != "STATUS_SUCCEEDED" {
            throw ProviderRequestError.unknown(providerLocalized("YouTube Music 操作失败", "YouTube Music write failed"))
        }
        return data
    }

    // MARK: - Identity & Multi-Signal Premium Verification

    func verifyIdentity(initial: Bool, overrideSession: YouTubeMusicSession? = nil) async throws -> (profile: PlatformProfile, isPremium: Bool?, visitor: String?) {
        let isOverride = overrideSession != nil
        guard let current = overrideSession ?? syncSessionIfNeeded() else { throw ProviderRequestError.needLogin }
        let menuData = try await post(path: "account/account_menu", body: [:], clientKind: .webRemix, overrideSession: overrideSession)
        let (headers, _) = YouTubeMusicParser.accountRenderers(menuData)
        guard let header = headers.first else {
            throw ProviderRequestError.needLogin
        }
        let ids = YouTubeMusicParser.accountIDs(header)
        if ids.conflict { throw ProviderRequestError.decoding("Account identity conflict") }
        let nickname = YouTubeMusicParser.label(header["accountName"])
        let menuKey = YouTubeMusicParser.responseKey(menuData)
        let menuSignedIn = YouTubeMusicParser.signedIn(menuData) == true

        var channelItem: YouTubeMusicParser.AccountItem?
        // Only query `.web` `accounts_list` when cookies cover `.youtube.com` (`parentDomain == true`);
        // music.youtube.com-only cookies cannot authenticate against www.youtube.com.
        if current.parentDomain && ((ids.channel.isEmpty && ids.handle.isEmpty) || (!initial && current.userID.hasPrefix("ytm-"))) {
            let listData = try await post(
                path: "account/accounts_list",
                body: [
                    "requestType": "ACCOUNTS_LIST_REQUEST_TYPE_CHANNEL_SWITCHER",
                    "callCircumstance": "SWITCHING_USERS_FULL"
                ],
                clientKind: .web,
                overrideSession: overrideSession
            )
            let (present, selected) = YouTubeMusicParser.accountItems(listData)
            if present, let resolved = YouTubeMusicParser.selectedIdentity(selected), !resolved.disabled && !resolved.conflict {
                var item = resolved
                let listKey = YouTubeMusicParser.responseKey(listData)
                if item.key.isEmpty && !item.name.isEmpty && !menuKey.isEmpty && menuKey == listKey && menuSignedIn && YouTubeMusicParser.signedIn(listData) == true {
                    item.key = menuKey
                }
                channelItem = item
            }
        }

        let aliases = [ids.channel, ids.handle, channelItem?.channel ?? "", channelItem?.handle ?? "", channelItem?.key ?? "", menuKey]
            .filter { !$0.isEmpty }
        let resolvedID: String
        if !initial && !current.userID.isEmpty && aliases.contains(current.userID) {
            resolvedID = current.userID
        } else if let first = aliases.first {
            resolvedID = first
        } else {
            throw ProviderRequestError.needLogin
        }
        if !initial && !current.userID.isEmpty && current.userID != resolvedID {
            throw ProviderRequestError.needLogin
        }

        if initial {
            let libData = try await post(
                path: "browse",
                body: ["browseId": "FEmusic_liked_playlists"],
                clientKind: .webRemix,
                overrideSession: overrideSession
            )
            if YouTubeMusicParser.signedIn(libData) == false {
                throw ProviderRequestError.needLogin
            }
        }

        let avatar = YouTubeMusicParser.cover(header["accountPhoto"]) ?? channelItem?.avatarURL
        let profile = PlatformProfile(
            userID: resolvedID,
            nickname: nickname.isEmpty ? resolvedID : nickname,
            avatarURL: avatar
        )
        let premium = YouTubeMusicParser.premiumFromMenu(menuData)
        if let premium, !isOverride {
            sessionStore.updatePremium(premium)
        }
        let ctxVisitor = YouTubeMusicSession.sanitizeVisitor(
            (menuData["responseContext"] as? [String: Any])?["visitorData"] as? String
        )
        let resolvedVisitor: String?
        if !ctxVisitor.isEmpty {
            resolvedVisitor = ctxVisitor
        } else if !isOverride && !visitorData.isEmpty {
            resolvedVisitor = visitorData
        } else {
            resolvedVisitor = current.visitor.isEmpty ? nil : current.visitor
        }
        return (profile, premium ?? current.premium, resolvedVisitor)
    }

    // MARK: - Player & Stream Resolution

    func resolvePlayer(videoID: String, fresh: Bool = false) async throws -> YouTubeMusicCipher.ExtractionResult {
        guard !YouTubeMusicParser.videoID(videoID).isEmpty else {
            throw ProviderRequestError.unknown(providerLocalized("无效的视频 ID", "Invalid video ID"))
        }
        let current = syncSessionIfNeeded()
        var body: [String: Any] = [
            "videoId": videoID,
            "isAudioOnly": true,
            "playbackContext": [
                "contentPlaybackContext": [
                    "signatureTimestamp": YouTubeMusicCipher.supportedSTS
                ]
            ]
        ]
        if let params = hint(for: videoID) {
            body["params"] = params
        }

        let isSignedIn = current != nil
        var isPremium = current?.premium == true
        var result: YouTubeMusicCipher.ExtractionResult?
        var webRemixError: Error?

        do {
            let data = try await read(path: "player", body: body, ttl: 25, fresh: fresh, clientKind: .webRemix)
            if case .premium = YouTubeMusicParser.premiumFromContext(data) {
                isPremium = true
                if isSignedIn { sessionStore.updatePremium(true) }
            } else if case .free = YouTubeMusicParser.premiumFromContext(data), current?.premium == nil {
                if isSignedIn { sessionStore.updatePremium(false) }
            }
            let extracted = YouTubeMusicCipher.extractStreams(
                from: data,
                videoID: videoID,
                signatureTimestamp: YouTubeMusicCipher.supportedSTS,
                isPremium: isPremium,
                isSignedIn: isSignedIn
            )
            if extracted.hasHighQualityAAC && isSignedIn {
                sessionStore.updatePremium(true)
                isPremium = true
            }
            result = extracted
        } catch let error as ProviderRequestError {
            if case .httpStatus(403, _) = error {
                webRemixError = error
            } else {
                throw error
            }
        }

        let canFallback = result == nil || (result!.playable.isEmpty && !result!.isLoginRequired && !result!.isMembershipRequired)

        // Fallback 1: unencrypted ANDROID_MUSIC player when WEB_REMIX returns unplayable/ciphered streams or 403.
        if canFallback {
            if let androidData = try? await read(
                path: "player",
                body: ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true],
                ttl: 25,
                fresh: fresh,
                clientKind: .androidMusic
            ) {
                let androidResult = YouTubeMusicCipher.extractStreams(
                    from: androidData,
                    videoID: videoID,
                    signatureTimestamp: nil,
                    isPremium: false,
                    isSignedIn: false
                )
                if !androidResult.playable.isEmpty {
                    result = androidResult
                }
            }
        }

        // Fallback 2: WEB client with supported STS when still unplayable for public videos.
        if (result == nil || (result!.playable.isEmpty && result!.needsWebFallback))
            && (current == nil || current?.parentDomain == true) {
            if let webData = try? await read(
                path: "player",
                body: [
                    "videoId": videoID,
                    "isAudioOnly": true,
                    "playbackContext": [
                        "contentPlaybackContext": [
                            "signatureTimestamp": YouTubeMusicCipher.supportedSTS
                        ]
                    ]
                ],
                ttl: 25,
                fresh: fresh,
                clientKind: .web
            ) {
                let webResult = YouTubeMusicCipher.extractStreams(
                    from: webData,
                    videoID: videoID,
                    signatureTimestamp: YouTubeMusicCipher.supportedSTS,
                    isPremium: isPremium || (result?.hasHighQualityAAC ?? false),
                    isSignedIn: isSignedIn
                )
                if !webResult.playable.isEmpty {
                    result = webResult
                }
            }
        }

        if let result {
            return result
        }
        throw webRemixError ?? ProviderRequestError.unknown(providerLocalized("未找到可播放的 AAC 音频流", "No playable AAC audio stream found"))
    }

    static func decorateStreamURL(_ stream: YouTubeMusicCipher.ExtractedStream) -> String {
        var url = stream.url
        if stream.addVersion {
            url += "&cver=\(defaultMusicVersion)"
        }
        if stream.addNonce {
            url += "&cpn=\(randomPlaybackNonce())"
        }
        return url
    }

    private static func randomPlaybackNonce() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<16).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    // MARK: - Pagination Helper

    func collect<T>(path: String, initial: [String: Any], browseBody: [String: Any]? = nil,
                    target: Int = Int.max, fresh: Bool = false, key: ((T) -> String)? = nil,
                    extract: ([String: Any]) -> ([T], String, Bool)) async throws -> (items: [T], more: Bool) {
        var items: [T] = []
        var cursors = Set<String>()
        var seen = Set<String>()
        var current = initial

        for _ in 0..<50 {
            try Task.checkCancellation()
            let (values, next, bodyToken) = extract(current)
            for value in values {
                if let key {
                    let id = key(value)
                    if !seen.insert(id).inserted { continue }
                }
                items.append(value)
            }
            if next.isEmpty { return (items, false) }
            if cursors.contains(next) { return (items, false) }
            if items.count >= target { return (items, true) }
            cursors.insert(next)

            if let browseBody, !bodyToken {
                current = try await read(path: path, body: browseBody, ttl: 30, fresh: fresh, cursor: next, clientKind: .webRemix)
            } else {
                current = try await read(path: path, body: ["continuation": next], ttl: 30, fresh: fresh, clientKind: .webRemix)
            }
        }
        return (items, true)
    }
}
