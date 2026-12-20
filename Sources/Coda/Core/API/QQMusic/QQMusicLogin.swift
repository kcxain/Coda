import Foundation
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Pure-native QQ / WeChat QR and SMS login for QQ Music (zero WebKit).
@MainActor
final class QQMusicQRLogin: PlatformQRLogin {
    private static let qqChannel = Channel(id: "qq", name: "QQ")
    private static let wechatChannel = Channel(id: "wechat", name: "微信")
    private static let wxUUIDRegex = try! NSRegularExpression(pattern: #"uuid=([A-Za-z0-9_-]+)""#)
    private static let wxPollRegex = try! NSRegularExpression(pattern: #"window\.wx_errcode\s*=\s*(\d+);\s*window\.wx_code\s*=\s*'([^']*)'"#)
    private static let ptuiArgRegex = try! NSRegularExpression(pattern: #"'((?:\\.|[^'\\])*)'|"((?:\\.|[^"\\])*)""#)

    private struct QQPendingSession {
        let session: URLSession
        let cookieStorage: HTTPCookieStorage
        var cookies: [String: String]
        let qrsig: String
    }

    private struct WeChatPendingSession {
        let uuid: String
        var scanned: Bool
    }

    private enum PendingCode {
        case qq(QQPendingSession)
        case wechat(WeChatPendingSession)
    }

    private var pending: PendingCode?
    private nonisolated let activeSessionLock = OSAllocatedUnfairLock<URLSession?>(initialState: nil)

    override init() {
        super.init()
        channel = Self.qqChannel
    }

    deinit {
        let session = activeSessionLock.withLock { current -> URLSession? in
            let old = current
            current = nil
            return old
        }
        session?.invalidateAndCancel()
    }

    override var methods: [Method] { [.qr, .sms] }

    override var channels: [Channel] { [Self.qqChannel, Self.wechatChannel] }

    private var isWeChat: Bool { channel?.id == Self.wechatChannel.id }

    override var prompt: String {
        isWeChat
            ? String(localized: "请使用微信扫描二维码并确认登录")
            : String(localized: "请使用 QQ 扫描二维码并确认登录")
    }

    override var singleDeviceHint: String? {
        isWeChat
            ? String(localized: "微信可能不支持从相册识别登录二维码，可能同时需要另一个设备用以登录")
            : String(localized: "单台设备可截屏后在 QQ 扫一扫中从相册识别")
    }

    override var hasPendingCode: Bool { pending != nil }

    override func discardPendingCode() {
        let tracked = activeSessionLock.withLock { current -> URLSession? in
            let old = current
            current = nil
            return old
        }
        tracked?.invalidateAndCancel()
        if case .qq(let sess) = pending, sess.session !== tracked {
            sess.session.invalidateAndCancel()
        }
        pending = nil
    }

    override func cancel() {
        discardPendingCode()
    }

    override func run() async throws -> Confirmed? {
        if pending == nil {
            beginNewCode()
            if isWeChat {
                try await startWeChatQR()
            } else {
                try await startQQQR()
            }
            status = String(localized: "等待扫码")
        }
        let appName = isWeChat ? "微信" : "QQ"
        return try await poll(confirmingIn: appName) { [weak self] in
            guard let self else { return .expired }
            return try await self.pollOnce()
        }
    }

    // MARK: - QR Creation

    private func makeIsolatedSession() -> (URLSession, HTTPCookieStorage) {
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = storage
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: NativePlatformHTTP.noRedirectDelegate, delegateQueue: nil)
        return (session, storage)
    }

    private static func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }

    private static func recordCookies(from response: HTTPURLResponse, url: URL, into dict: inout [String: String], storage: HTTPCookieStorage? = nil) {
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { acc, pair in
            if let k = pair.key as? String, let v = pair.value as? String { acc[k] = v }
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        for cookie in parsed where !cookie.name.isEmpty {
            dict[cookie.name] = cookie.value
            storage?.setCookie(cookie)
        }
    }

    private func startWeChatQR() async throws {
        let entry = "https://open.weixin.qq.com/connect/qrconnect?" + QQMusicHelpers.queryString([
            ("appid", "wx48db31d50e334801"),
            ("redirect_uri", "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/"),
            ("response_type", "code"),
            ("scope", "snsapi_login"),
            ("state", "STATE"),
            ("href", "https://y.qq.com/mediastyle/music_v17/src/css/popup_wechat.css#wechat_redirect"),
        ])
        let (session, _) = makeIsolatedSession()
        defer { session.invalidateAndCancel() }

        var pageReq = URLRequest(url: URL(string: entry)!)
        pageReq.timeoutInterval = 16
        pageReq.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        let (pageData, _) = try await session.data(for: pageReq)
        let pageText = String(decoding: pageData, as: UTF8.self)
        guard let match = Self.wxUUIDRegex.firstMatch(in: pageText, range: NSRange(pageText.startIndex..., in: pageText)),
              let range = Range(match.range(at: 1), in: pageText) else {
            throw QQMusicRPCError.invalidResponse("获取微信登录二维码失败")
        }
        let uuid = String(pageText[range])

        var imgReq = URLRequest(url: URL(string: "https://open.weixin.qq.com/connect/qrcode/\(uuid)")!)
        imgReq.timeoutInterval = 16
        imgReq.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        imgReq.setValue(entry, forHTTPHeaderField: "Referer")
        let (imgData, _) = try await session.data(for: imgReq)
        guard let img = Self.platformImage(from: imgData) else {
            throw QQMusicRPCError.invalidResponse("微信登录二维码图片解码失败")
        }
        image = img
        pending = .wechat(.init(uuid: uuid, scanned: false))
    }

    private func startQQQR() async throws {
        let (session, storage) = makeIsolatedSession()
        var handedOff = false
        defer {
            if !handedOff { session.invalidateAndCancel() }
        }
        var cookieMap: [String: String] = [:]

        let xloginURL = URL(string: "https://xui.ptlogin2.qq.com/cgi-bin/xlogin?appid=716027609&daid=383&style=33&login_text=%E7%99%BB%E5%BD%95&hide_title_bar=1&hide_border=1&target=self&s_url=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&pt_3rd_aid=100497308&theme=2&verify_theme=")!
        var xloginReq = URLRequest(url: xloginURL)
        xloginReq.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await session.data(for: xloginReq), let http = resp as? HTTPURLResponse {
            Self.recordCookies(from: http, url: xloginURL, into: &cookieMap, storage: storage)
        }

        let tVal = String(format: "%.6f", Double.random(in: 0..<1))
        let qrURLString = "https://ssl.ptlogin2.qq.com/ptqrshow?" + QQMusicHelpers.queryString([
            ("appid", "716027609"), ("e", "2"), ("l", "M"), ("s", "3"), ("d", "72"),
            ("v", "4"), ("t", tVal), ("daid", "383"), ("pt_3rd_aid", "100497308"),
        ])
        let qrURL = URL(string: qrURLString)!
        var qrReq = URLRequest(url: qrURL)
        qrReq.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        qrReq.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        let (qrData, qrResp) = try await session.data(for: qrReq)
        if let http = qrResp as? HTTPURLResponse {
            Self.recordCookies(from: http, url: qrURL, into: &cookieMap, storage: storage)
        }
        let qrsig = cookieMap["qrsig"]
            ?? storage.cookies(for: qrURL)?.first(where: { $0.name == "qrsig" })?.value
            ?? ""
        guard !qrsig.isEmpty else {
            throw QQMusicRPCError.server("获取 QQ 二维码失败，请检查网络后重试")
        }
        guard let img = Self.platformImage(from: qrData) else {
            throw QQMusicRPCError.invalidResponse("QQ 二维码图片解码失败")
        }
        image = img
        let previous = activeSessionLock.withLock { current -> URLSession? in
            let old = current
            current = session
            return old
        }
        previous?.invalidateAndCancel()
        pending = .qq(.init(session: session, cookieStorage: storage, cookies: cookieMap, qrsig: qrsig))
        handedOff = true
    }

    // MARK: - Polling

    private func pollOnce() async throws -> PollResult {
        guard let current = pending else { return .expired }
        switch current {
        case .wechat(var sess):
            var params = [("uuid", sess.uuid), ("_", String(Int64(Date().timeIntervalSince1970 * 1000)))]
            if sess.scanned { params.append(("last", "404")) }
            let url = URL(string: "https://lp.open.weixin.qq.com/connect/l/qrconnect?" + QQMusicHelpers.queryString(params))!
            var req = URLRequest(url: url)
            req.timeoutInterval = 16
            req.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://open.weixin.qq.com/", forHTTPHeaderField: "Referer")
            let text: String
            do {
                let (data, _) = try await NativePlatformHTTP.downloadSession.data(for: req)
                text = String(decoding: data, as: UTF8.self)
            } catch {
                return .waiting
            }
            guard let match = Self.wxPollRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let codeRange = Range(match.range(at: 1), in: text),
                  let tokenRange = Range(match.range(at: 2), in: text) else {
                return .error("微信登录状态异常")
            }
            let errcode = String(text[codeRange])
            let wxCode = String(text[tokenRange])
            switch errcode {
            case "408": return .waiting
            case "404":
                sess.scanned = true
                pending = .wechat(sess)
                return .scanned
            case "402": return .expired
            case "403": return .error("微信已取消登录")
            case "405" where !wxCode.isEmpty:
                let data = try await QQMusicClient.shared.loginCall(
                    method: "Login",
                    params: ["code": wxCode, "strAppid": "wx48db31d50e334801"],
                    comm: ["tmeLoginType": 1]
                )
                let res = try QQMusicAuth.loginResponseToCredentials(data, defaultLoginType: 1)
                return .success(.init(credentials: res.credentials, nickname: res.nickname))
            default:
                return .error("微信扫码失败（\(errcode)）")
            }

        case .qq(var sess):
            var pollCookie = "qrsig=\(sess.qrsig)"
            if let sig = sess.cookies["pt_login_sig"], !sig.isEmpty {
                pollCookie += "; pt_login_sig=\(sig)"
            }
            let urlString = "https://ssl.ptlogin2.qq.com/ptqrlogin?" + QQMusicHelpers.queryString([
                ("u1", "https://graph.qq.com/oauth2.0/login_jump"),
                ("ptqrtoken", String(QQMusicHelpers.hash33(sess.qrsig))),
                ("ptredirect", "0"), ("h", "1"), ("t", "1"), ("g", "1"), ("from_ui", "1"),
                ("ptlang", "2052"),
                ("action", "0-0-\(Int64(Date().timeIntervalSince1970 * 1000))"),
                ("js_ver", "22080914"), ("js_type", "1"),
                ("login_sig", sess.cookies["pt_login_sig"] ?? ""),
                ("pt_uistyle", "40"), ("aid", "716027609"), ("daid", "383"),
                ("pt_3rd_aid", "100497308"), ("o1vId", "49283d5cbb01a744d46314da4608d929"),
            ])
            let url = URL(string: urlString)!
            var req = URLRequest(url: url)
            req.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
            req.setValue(pollCookie, forHTTPHeaderField: "Cookie")
            let (data, resp) = try await sess.session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                Self.recordCookies(from: http, url: url, into: &sess.cookies, storage: sess.cookieStorage)
            }
            pending = .qq(sess)
            let text = String(decoding: data, as: UTF8.self)
            guard let parsed = Self.parsePTUI(text) else {
                return .error("QQ 登录接口异常，请重试")
            }
            if parsed.code == "65" || parsed.code == "68" { return .expired }
            if parsed.code == "67" { return .scanned }
            if parsed.code == "0" {
                guard let redirectURL = parsed.url else {
                    return .error("登录成功但凭证获取失败")
                }
                do {
                    try await completeQQOAuth(&sess, redirectURL: redirectURL)
                } catch {
                    return .error(error.localizedDescription)
                }
                let nick = QQMusicAuth.usableNickname(parsed.nickname) ?? QQMusicAuth.fallbackNickname(from: sess.cookies)
                return .success(.init(credentials: sess.cookies, nickname: nick))
            }
            return .waiting
        }
    }

    private static func parsePTUI(_ text: String) -> (code: String, url: String?, nickname: String)? {
        guard let open = text.firstIndex(of: "("),
              let close = text.lastIndex(of: ")"),
              close > open else { return nil }
        let inner = String(text[text.index(after: open)..<close])
        let ns = inner as NSString
        var parts: [String] = []
        for match in ptuiArgRegex.matches(in: inner, range: NSRange(location: 0, length: ns.length)) {
            let raw: String
            if match.range(at: 1).location != NSNotFound {
                raw = ns.substring(with: match.range(at: 1))
            } else if match.range(at: 2).location != NSNotFound {
                raw = ns.substring(with: match.range(at: 2))
            } else {
                continue
            }
            parts.append(
                raw.replacingOccurrences(of: "\\'", with: "'")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            )
        }
        guard parts.count >= 5 else { return nil }
        let url = parts.dropFirst().first { $0.hasPrefix("https://") || $0.hasPrefix("http://") }
        return (parts[0], url, parts.last ?? "")
    }

    private func completeQQOAuth(_ sess: inout QQPendingSession, redirectURL: String) async throws {
        var current = redirectURL
        for _ in 0..<6 {
            guard let url = URL(string: current),
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  host == "qq.com" || host.hasSuffix(".qq.com") else {
                throw QQMusicRPCError.server("QQ 登录跳转地址无效，请重新扫码")
            }
            var req = URLRequest(url: url)
            req.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
            let (_, resp) = try await sess.session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw ProviderRequestError.network
            }
            Self.recordCookies(from: http, url: url, into: &sess.cookies, storage: sess.cookieStorage)
            if http.statusCode >= 400 {
                throw QQMusicRPCError.server("QQ 扫码已确认，但登录会话建立失败，请重新扫码")
            }
            guard (300..<400).contains(http.statusCode),
                  let loc = http.value(forHTTPHeaderField: "Location"),
                  let resolved = URL(string: loc, relativeTo: url)?.absoluteString else {
                break
            }
            current = resolved
        }

        let graphURL = URL(string: "https://graph.qq.com/oauth2.0/authorize")!
        let graphCookies = sess.cookieStorage.cookies(for: graphURL) ?? []
        let graphKey = graphCookies.first(where: { $0.name == "p_skey" })?.value
            ?? graphCookies.first(where: { $0.name == "skey" })?.value
            ?? sess.cookies["p_skey"]
            ?? sess.cookies["skey"]
            ?? ""
        guard !graphKey.isEmpty else {
            throw QQMusicRPCError.server("QQ 扫码已确认，但未取得授权会话，请重新扫码")
        }

        let fields: [String: String] = [
            "response_type": "code",
            "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "all",
            "state": "state",
            "switch": "",
            "from_ptlogin": "1",
            "src": "1",
            "update_auth": "1",
            "openapi": "80901010_1030",
            "g_tk": String(QQMusicHelpers.hash5381(graphKey)),
            "auth_time": String(Int64(Date().timeIntervalSince1970 * 1000)),
            "ui": "DFEC5395-9E69-4D3E-96A6-300BB770874D",
        ]
        var authReq = URLRequest(url: graphURL)
        authReq.httpMethod = "POST"
        authReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        authReq.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        authReq.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
        authReq.httpBody = Data(QQMusicHelpers.formEncode(fields).utf8)
        let (_, authResp) = try await sess.session.data(for: authReq)
        guard let http = authResp as? HTTPURLResponse else {
            throw ProviderRequestError.network
        }
        Self.recordCookies(from: http, url: graphURL, into: &sess.cookies, storage: sess.cookieStorage)
        guard (300..<400).contains(http.statusCode),
              let loc = http.value(forHTTPHeaderField: "Location"),
              let resolved = URL(string: loc, relativeTo: graphURL),
              let code = URLComponents(url: resolved, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw QQMusicRPCError.server("QQ 授权未返回凭证（HTTP \(http.statusCode)），请重新扫码")
        }
        try await exchangeQQCode(&sess, code: code)
    }

    private func exchangeQQCode(_ sess: inout QQPendingSession, code: String) async throws {
        let url = URL(string: QQMusicConstants.musicuURL)!
        let body: [String: Any] = [
            "comm": ["g_tk": 5381, "platform": "yqq", "ct": 24, "cv": 0],
            "req": ["module": "QQConnectLogin.LoginServer", "method": "QQLogin", "param": ["code": code]],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(QQMusicConstants.chromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await sess.session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw QQMusicRPCError.server("QQ 授权已完成，但 QQ 音乐登录失败，请重试")
        }
        Self.recordCookies(from: http, url: url, into: &sess.cookies, storage: sess.cookieStorage)
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: data, as: UTF8.self)),
              (QQMusicHelpers.optionalInt(json["code"]) ?? 0) == 0 else {
            throw QQMusicRPCError.server("QQ 音乐拒绝登录，请重新登录")
        }
        let reqBlock = json["req"] as? [String: Any]
        if let reqCode = QQMusicHelpers.optionalInt(reqBlock?["code"]), reqCode != 0 {
            throw QQMusicRPCError.server("QQ 音乐凭证换取失败（\(reqCode)），请重新登录")
        }
        if let d = reqBlock?["data"] as? [String: Any] {
            let musickey = QQMusicHelpers.str(d["musickey"])
            if !musickey.isEmpty {
                sess.cookies["musickey"] = musickey
                sess.cookies["qm_keyst"] = musickey
                sess.cookies["qqmusic_key"] = musickey
            }
            let strMusicID = QQMusicHelpers.str(d["str_musicid"])
            let musicID = QQMusicHelpers.str(d["musicid"])
            if QQMusicAuth.hasUsableAccountID(strMusicID) {
                sess.cookies["str_musicid"] = strMusicID
                sess.cookies["uin"] = strMusicID
            } else if !musicID.isEmpty, musicID != "0" {
                sess.cookies["uin"] = musicID
            }
            let encUin = QQMusicHelpers.str(d["encryptUin"])
            if !encUin.isEmpty { sess.cookies["encryptUin"] = encUin }
            if let lt = QQMusicHelpers.optionalInt(d["loginType"]), (1...2).contains(lt) {
                sess.cookies["music_login_type"] = String(lt)
            }
            for k in ["openid", "unionid", "refresh_token", "refresh_key", "musickeyCreateTime", "keyExpiresIn"] {
                let v = QQMusicHelpers.str(d[k])
                if !v.isEmpty { sess.cookies[k] = v }
            }
        }
        let hasKey = ["musickey", "qqmusic_key", "qm_keyst", "music_key"].contains { !(sess.cookies[$0] ?? "").isEmpty }
        guard QQMusicAuth.hasUsableAccountID(QQMusicAuth.accountID(from: sess.cookies)), hasKey else {
            throw QQMusicRPCError.server("QQ 已授权，但未取得 QQ 音乐登录凭证，请重新登录")
        }
    }

    // MARK: - SMS Login

    private static let phoneProblems: [Int: String] = [
        20271: "验证码错误",
        20261: "登录参数错误",
        20277: "账号受限，请到 QQ 音乐 App 处理",
        20278: "账号受限，请到 QQ 音乐 App 处理",
        20450: "账号受限，请到 QQ 音乐 App 处理",
        20279: "这个账号登录的设备数已到上限，请到 QQ 音乐 App 移除设备",
        100001: "验证码发送太频繁，请稍后再试",
        104604: "操作太频繁，请稍后再试",
    ]

    private static func mapPhoneError(_ error: Error) -> Error {
        guard let rpc = error as? QQMusicRPCError else { return error }
        let code = rpc.rpcCode ?? 0
        if rpc.isAuthRequired {
            return QQMusicRPCError.server("QQ 音乐拒绝了这次请求，请核对手机号和验证码（\(code)）", code: code)
        }
        if code == 20276 {
            return QQMusicRPCError.server("QQ 音乐要求滑动安全验证，请改用 QQ 或微信扫码登录（20276）", code: code)
        }
        guard code != 0 else { return error }
        let msg = phoneProblems[code] ?? "QQ 音乐手机号登录失败"
        return QQMusicRPCError.server("\(msg)（\(code)）", code: code)
    }

    override func sendSmsCode(phone: String) async throws -> Int {
        do {
            _ = try await QQMusicClient.shared.loginCall(
                method: "SendPhoneAuthCode",
                params: ["tmeAppid": "qqmusic", "areaCode": "86", "phoneNo": phone],
                comm: ["tmeLoginMethod": 3]
            )
            return 60
        } catch {
            throw Self.mapPhoneError(error)
        }
    }

    override func signIn(phone: String, smsCode: String) async throws -> Confirmed {
        do {
            let data = try await QQMusicClient.shared.loginCall(
                method: "Login",
                params: ["phoneNo": phone, "code": smsCode, "loginMode": 1],
                comm: ["tmeLoginMethod": 3, "tmeLoginType": 0]
            )
            let res = try QQMusicAuth.loginResponseToCredentials(data, defaultLoginType: 2)
            return Confirmed(credentials: res.credentials, nickname: res.nickname)
        } catch {
            throw Self.mapPhoneError(error)
        }
    }
}
