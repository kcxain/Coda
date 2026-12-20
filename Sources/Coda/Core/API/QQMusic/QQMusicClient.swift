import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Pure-native HTTP, RPC, QIMEI bootstrap, zzc/ag-1 transport, credential renewal,
/// and vkey/CDN-probe playback client for QQ Music.
final class QQMusicClient: @unchecked Sendable {
    static let shared = QQMusicClient()

    private let deviceDefaultsKey = "qqmusic.collectionDevice.v1"
    private let guidDefaultsKey = "qqmusic.guid.v1"

    private let stateLock = NSLock()
    private var _cookies: [String: String] = [:]
    private var _device: QQDeviceInfo
    private var _renewalRetryAt: Date = .distantPast
    private var _playbackRenewalAt: Date = .distantPast

    private var bootstrapTask: Task<QQDeviceInfo, Error>?
    private var renewTask: Task<Bool, Never>?

    private static let maxCacheEntries = 128

    // Playback & validity caches
    private var detailCache: [String: (val: QQSongDetailInfo, exp: Date)] = [:]
    private var vkeyCache: [String: (val: VKeyAnswer, exp: Date)] = [:]
    private var slowHosts: [String: Date] = [:]
    private var rememberedHost: (base: String, exp: Date)?
    private var loginValidityCache: (key: String, val: MusicAccountValidity, exp: Date)?
    private var cachedEncryptedUIN: (id: String, enc: String)?

    /// Dedicated ephemeral session (no URLCache; cookies set explicitly per call).
    private let session: URLSession = NativePlatformHTTP.makeEphemeralSession(
        requestTimeout: 20, resourceTimeout: 30
    )

    /// Callback invoked on credential renewal so `QQMusicPlatform` can persist updated cookies.
    var onCredentialsRenewed: (@Sendable ([String: String]) -> Void)?

    private init() {
        if let data = UserDefaults.standard.data(forKey: "qqmusic.collectionDevice.v1"),
           let saved = try? JSONDecoder().decode(QQDeviceInfo.self, from: data),
           !saved.openID.isEmpty {
            _device = saved
        } else {
            let created = QQDeviceInfo.generate()
            _device = created
            if let data = try? JSONEncoder().encode(created) {
                UserDefaults.standard.set(data, forKey: "qqmusic.collectionDevice.v1")
            }
        }
    }

    // MARK: - Synchronized Cookie State

    var cookies: [String: String] {
        stateLock.withLock { _cookies }
    }

    func setCookies(_ newCookies: [String: String], resetRetry: Bool = true) {
        let nextID = QQMusicAuth.uin(of: newCookies)
        stateLock.withLock {
            _cookies = newCookies
            if resetRetry { _renewalRetryAt = .distantPast }
            loginValidityCache = nil
            if cachedEncryptedUIN?.id != nextID {
                cachedEncryptedUIN = nil
            }
        }
    }

    func clearTransientCache() {
        stateLock.withLock {
            detailCache.removeAll()
            vkeyCache.removeAll()
            slowHosts.removeAll()
            rememberedHost = nil
        }
    }

    func invalidateStream(songmid: String) {
        guard !songmid.isEmpty else { return }
        let needle = "|\(songmid)|"
        stateLock.withLock {
            vkeyCache = vkeyCache.filter { !$0.key.contains(needle) }
            rememberedHost = nil
        }
    }

    func cachedEncryptedID(for userID: String) -> String? {
        stateLock.withLock {
            cachedEncryptedUIN?.id == userID ? cachedEncryptedUIN?.enc : nil
        }
    }

    func rememberEncryptedID(_ encryptedID: String, for userID: String) {
        guard !userID.isEmpty, !encryptedID.isEmpty else { return }
        stateLock.withLock {
            cachedEncryptedUIN = (userID, encryptedID)
        }
    }

    func clearCookies() {
        stateLock.withLock {
            _cookies = [:]
            _renewalRetryAt = .distantPast
            loginValidityCache = nil
            cachedEncryptedUIN = nil
        }
    }

    var isLoggedIn: Bool { QQMusicAuth.isLoggedIn(cookies) }
    var uin: String { QQMusicAuth.uin(of: cookies) }
    var gtk: Int { QQMusicAuth.gtk(of: cookies) }
    var loginKey: String { QQMusicAuth.loginKey(of: cookies) }

    func collectionCredential() -> QQCollectionCredential? {
        QQMusicAuth.collectionCredential(from: cookies)
    }

    func requireCollectionCredential() throws -> QQCollectionCredential {
        guard isLoggedIn else { throw QQMusicRPCError.authRequired("需要登录") }
        guard let cred = collectionCredential() else {
            throw QQMusicRPCError.authRequired("缺少 QQ 音乐收藏凭证，请重新登录 QQ 音乐")
        }
        return cred
    }

    func deviceGuid() -> String {
        if let saved = UserDefaults.standard.string(forKey: guidDefaultsKey), !saved.isEmpty {
            return saved
        }
        let guid = String(Int.random(in: 100_000_000...999_999_999))
        UserDefaults.standard.set(guid, forKey: guidDefaultsKey)
        return guid
    }

    private func saveDevice(_ dev: QQDeviceInfo) {
        stateLock.withLock { _device = dev }
        if let data = try? JSONEncoder().encode(dev) {
            UserDefaults.standard.set(data, forKey: deviceDefaultsKey)
        }
    }

    // MARK: - Crypto Helpers

    private static func rsaEncryptPKCS1(_ plaintext: String) throws -> String {
        guard let derData = Data(base64Encoded: QQMusicConstants.qimeiRSADERBase64) else {
            throw QQMusicRPCError.invalidResponse("QIMEI RSA key decode failed")
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(derData as CFData, attributes as CFDictionary, &error) else {
            throw QQMusicRPCError.invalidResponse("QIMEI RSA key creation failed")
        }
        guard let encrypted = SecKeyCreateEncryptedData(
            secKey,
            .rsaEncryptionPKCS1,
            Data(plaintext.utf8) as CFData,
            &error
        ) as Data? else {
            throw QQMusicRPCError.invalidResponse("QIMEI RSA encrypt failed")
        }
        return encrypted.base64EncodedString()
    }

    private static func aesCBCEncrypt(_ plaintext: String, key: String) throws -> String {
        let keyData = Data(key.utf8)
        let plainData = Data(plaintext.utf8)
        var outLength = 0
        var outData = Data(count: plainData.count + kCCBlockSizeAES128)
        let status = outData.withUnsafeMutableBytes { outBytes in
            plainData.withUnsafeBytes { inBytes in
                keyData.withUnsafeBytes { keyBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, keyData.count,
                        keyBytes.baseAddress,
                        inBytes.baseAddress, plainData.count,
                        outBytes.baseAddress, outBytes.count,
                        &outLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw QQMusicRPCError.invalidResponse("QIMEI AES encrypt failed (\(status))")
        }
        return outData.prefix(outLength).base64EncodedString()
    }

    static func webSignature(_ bodyBytes: Data) -> String {
        let digest = Array(Insecure.SHA1.hash(data: bodyBytes))
        let hexChars = Array(digest.map { String(format: "%02X", $0) }.joined())
        let prefix = [23, 14, 6, 36, 16, 7, 19].map { hexChars[$0] }
        let suffix = [16, 1, 32, 12, 19, 27, 8, 5].map { hexChars[$0] }
        let xored = zip(digest, QQMusicConstants.webSignMask).map(^)
        let middle = Data(xored).base64EncodedString().filter { $0 != "/" && $0 != "+" && $0 != "=" }
        return ("zzc" + String(prefix) + middle + String(suffix)).lowercased()
    }

    // MARK: - QIMEI Bootstrap & Android Collection RPC

    private func deviceComm(_ dev: QQDeviceInfo) -> [String: Any] {
        var f: [String: Any] = [
            "ct": 11, "cv": 14090008, "v": 14090008, "chid": "10003505", "tmeAppID": "qqmusic",
            "QIMEI": dev.qimei ?? "", "QIMEI36": dev.qimei36 ?? "",
            "OpenUDID": dev.openID, "udid": dev.openID, "OpenUDID2": dev.openID,
            "aid": dev.androidID, "os_ver": "10", "phonetype": "MI 6",
            "devicelevel": "29", "newdevicelevel": "29", "rom": dev.fingerprint,
        ]
        if let uid = dev.uid, !uid.isEmpty { f["uid"] = uid }
        if let sid = dev.sid, !sid.isEmpty { f["sid"] = sid }
        return f
    }

    private func checkRPC(_ json: [String: Any], method: String) throws -> [String: Any] {
        func check(_ val: Any?) throws {
            guard let code = QQMusicHelpers.optionalInt(val) else {
                throw QQMusicRPCError.invalidResponse("QQ Music \(method)")
            }
            if QQMusicConstants.expiredCodes.contains(code) {
                throw QQMusicRPCError.authRequired("QQ 音乐登录已过期，请重新登录", code: code)
            }
            if code != 0 {
                let data = (json["req_0"] as? [String: Any])?["data"] as? [String: Any]
                throw QQMusicRPCError.server("QQ 音乐 \(method) 失败（\(code)）", code: code, data: data)
            }
        }
        try check(json["code"])
        guard let block = json["req_0"] as? [String: Any] else {
            throw QQMusicRPCError.invalidResponse("QQ Music \(method)")
        }
        try check(block["code"])
        if block["subcode"] != nil { try check(block["subcode"]) }
        guard let data = block["data"] as? [String: Any] else {
            throw QQMusicRPCError.invalidResponse("QQ Music \(method)")
        }
        return data
    }

    private func fetchQIMEI(_ dev: QQDeviceInfo, date: Date = Date(), retryClock: Bool = true) async throws -> QQDeviceInfo {
        let ts = Int64(date.timeIntervalSince1970)
        let appKey = "0AND0HD6FE4HY80F"
        let key = QQMusicHelpers.randomHex(16)
        let nonce = QQMusicHelpers.randomHex(16)
        let extra = "{\"appKey\":\"\(appKey)\"}"

        let utcFormatter = DateFormatter()
        utcFormatter.locale = Locale(identifier: "en_US_POSIX")
        utcFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        utcFormatter.dateFormat = "yyyy-MM"
        let month = utcFormatter.string(from: date)
        let beaconDate = "\(month)-01\(Int.random(in: 100_000...999_999)).\(Int.random(in: 100_000_000...999_999_999))"
        let dated: Set<Int> = [1, 2, 13, 14, 17, 18, 21, 22, 25, 26, 29, 30, 33, 34, 37, 38]
        var beacon = ""
        for i in 1...40 {
            let val: String
            if i == 3 { val = "0000000000000000" }
            else if i == 4 { val = QQMusicHelpers.randomHex(16).replacingOccurrences(of: "0", with: "1") }
            else if dated.contains(i) { val = beaconDate }
            else { val = String(Int.random(in: 0...9999)) }
            beacon += "k\(i):\(val);"
        }

        utcFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let uptime = utcFormatter.string(from: date.addingTimeInterval(-TimeInterval(Int.random(in: 0...14400))))
        let reservedObj: [String: String] = [
            "harmony": "0", "clone": "0", "containe": "",
            "oz": "UhYmelwouA+V2nPWbOvLTgN2/m8jwGB+yUB5v9tysQg=",
            "oo": "Xecjt+9S1+f8Pz2VLSxgpw==", "kelong": "0", "uptimes": uptime,
            "multiUser": "0", "bod": "Xiaomi", "dv": "sagit", "firstLevel": "",
            "manufact": "Xiaomi", "name": "MI 6", "host": "se.infra", "kernel": dev.kernel,
        ]
        let reservedData = try JSONSerialization.data(withJSONObject: reservedObj)
        let reserved = String(decoding: reservedData, as: UTF8.self)

        let payloadObj: [String: Any] = [
            "androidId": dev.androidID, "platformId": 1, "appKey": appKey, "appVersion": "14.9.0.8",
            "beaconIdSrc": beacon, "brand": "Xiaomi", "channelId": "10003505", "cid": "",
            "imei": dev.imei, "imsi": "", "mac": "", "model": "MI 6", "networkType": "unknown",
            "oaid": "", "osVersion": "Android 10,level 29", "qimei": "", "qimei36": "",
            "sdkVersion": "1.2.13.6", "targetSdkVersion": "33", "audit": "", "userId": "{}",
            "packageId": "com.tencent.qqmusic", "deviceType": "Phone", "sdkName": "", "reserved": reserved,
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payloadObj)
        let payload = String(decoding: payloadData, as: UTF8.self)

        let wrappedKey = try Self.rsaEncryptPKCS1(key)
        let params = try Self.aesCBCEncrypt(payload, key: key)
        let headerSign = Data("qimei_qq_androidpzAuCmaFAaFaHrdakPjLIEqKrGnSOOvH\(ts)".utf8).md5Hex()
        let paramSign = Data("\(wrappedKey)\(params)\(ts * 1000)\(nonce)ZdJqM15EeO2zWc08\(extra)".utf8).md5Hex()

        let bodyObj: [String: Any] = [
            "app": 0, "os": 1,
            "qimeiParams": [
                "key": wrappedKey, "params": params, "time": String(ts),
                "nonce": nonce, "sign": paramSign, "extra": extra,
            ],
        ]
        var request = URLRequest(url: URL(string: "https://api.tencentmusic.com/tme/trpc/proxy")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("GetQimei", forHTTPHeaderField: "method")
        request.setValue("trpc.tme_datasvr.qimeiproxy.QimeiProxy", forHTTPHeaderField: "service")
        request.setValue("qimei_qq_android", forHTTPHeaderField: "appid")
        request.setValue(headerSign, forHTTPHeaderField: "sign")
        request.setValue("QQMusic", forHTTPHeaderField: "User-Agent")
        request.setValue(String(ts), forHTTPHeaderField: "timestamp")

        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let text = String(decoding: data, as: UTF8.self)
        let outer = QQMusicHelpers.parseJSONText(text)
        let inner: [String: Any]?
        if let s = outer?["data"] as? String {
            inner = QQMusicHelpers.parseJSONText(s)
        } else {
            inner = outer?["data"] as? [String: Any]
        }
        let innerData = inner?["data"] as? [String: Any]
        let q16 = QQMusicHelpers.str(innerData?["q16"])
        let q36 = QQMusicHelpers.str(innerData?["q36"])

        if http?.statusCode != 200 || q16.isEmpty || q36.isEmpty {
            if retryClock, let dateHeader = http?.value(forHTTPHeaderField: "Date") {
                let httpDateFmt = DateFormatter()
                httpDateFmt.locale = Locale(identifier: "en_US_POSIX")
                httpDateFmt.timeZone = TimeZone(abbreviation: "GMT")
                httpDateFmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let serverDate = httpDateFmt.date(from: dateHeader),
                   abs(serverDate.timeIntervalSince(date)) > 300 {
                    return try await fetchQIMEI(dev, date: serverDate, retryClock: false)
                }
            }
            throw QQMusicRPCError.server("QQ 音乐设备验证失败")
        }

        var updated = dev
        updated.qimei = q16
        updated.qimei36 = q36
        updated.qimeiExpiry = Date().timeIntervalSince1970 + 86400
        return updated
    }

    func collectionRPC(
        _ dev: QQDeviceInfo,
        module: String,
        method: String,
        param: [String: Any],
        cred: QQCollectionCredential? = nil,
        overrides: [String: Any]? = nil
    ) async throws -> [String: Any] {
        var comm = deviceComm(dev)
        var request = URLRequest(url: URL(string: QQMusicConstants.musicuURL)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(QQMusicConstants.androidAppUA, forHTTPHeaderField: "User-Agent")
        if let cred {
            comm["qq"] = cred.id
            comm["authst"] = cred.key
            comm["tmeLoginType"] = cred.loginType
            request.setValue(cred.cookie, forHTTPHeaderField: "Cookie")
        }
        if let overrides {
            for (k, v) in overrides { comm[k] = v }
        }
        let payload: [String: Any] = [
            "comm": comm,
            "req_0": ["module": module, "method": method, "param": param],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderRequestError.network }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderRequestError.httpStatus(http.statusCode, "")
        }
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: data, as: UTF8.self)) else {
            throw QQMusicRPCError.invalidResponse("QQ Music \(method)")
        }
        return try checkRPC(json, method: method)
    }

    func readyDevice() async throws -> QQDeviceInfo {
        let (existing, activeTask) = stateLock.withLock { (_device, bootstrapTask) }
        if let expiry = existing.qimeiExpiry, expiry > Date().timeIntervalSince1970,
           let sid = existing.sid, !sid.isEmpty {
            return existing
        }
        if let activeTask { return try await activeTask.value }

        let task = Task<QQDeviceInfo, Error> {
            defer { stateLock.withLock { bootstrapTask = nil } }
            var dev = stateLock.withLock { _device }
            if (dev.qimeiExpiry ?? 0) <= Date().timeIntervalSince1970 {
                dev = try await self.fetchQIMEI(dev)
            }
            let data = try await self.collectionRPC(
                dev,
                module: "music.getSession.session",
                method: "GetSession",
                param: ["uid": dev.uid ?? "", "vkey": 0, "caller": 0]
            )
            let info = data["session"] as? [String: Any]
            let uid = QQMusicHelpers.str(info?["uid"])
            let sid = QQMusicHelpers.str(info?["sid"])
            guard !uid.isEmpty, !sid.isEmpty else {
                throw QQMusicRPCError.invalidResponse("QQ Music GetSession")
            }
            dev.uid = uid
            dev.sid = sid
            self.saveDevice(dev)
            return dev
        }
        stateLock.withLock { bootstrapTask = task }
        return try await task.value
    }

    func loginCall(
        method: String,
        params: [String: Any],
        comm: [String: Any] = [:],
        cred: QQCollectionCredential? = nil
    ) async throws -> [String: Any] {
        let dev = try await readyDevice()
        return try await collectionRPC(
            dev,
            module: "music.login.LoginServer",
            method: method,
            param: params,
            cred: cred,
            overrides: comm.isEmpty ? nil : comm
        )
    }

    @discardableResult
    func renewCredential(force: Bool) async -> Bool {
        if let active = stateLock.withLock({ renewTask }) {
            return await active.value
        }
        let task = Task<Bool, Never> {
            defer { stateLock.withLock { renewTask = nil } }
            let saved = self.cookies
            guard let cred = QQMusicAuth.collectionCredential(from: saved),
                  !(saved["refresh_token"] ?? "").isEmpty || !(saved["refresh_key"] ?? "").isEmpty else {
                return false
            }
            let now = Date()
            let retryAt = stateLock.withLock { _renewalRetryAt }
            if retryAt > now { return false }

            let created = Double(saved["musickeyCreateTime"] ?? "") ?? 0
            let lifetime = Double(saved["keyExpiresIn"] ?? "") ?? 0
            if !force {
                if created <= 0 || lifetime <= 0 || (created + lifetime - QQMusicConstants.renewalLeadSeconds) > now.timeIntervalSince1970 {
                    return false
                }
            }

            let data: [String: Any]
            do {
                data = try await self.loginCall(
                    method: "Login",
                    params: [
                        "openid": saved["openid"] ?? "",
                        "refresh_token": saved["refresh_token"] ?? "",
                        "str_musicid": cred.id,
                        "musickey": cred.key,
                        "unionid": saved["unionid"] ?? "",
                        "refresh_key": saved["refresh_key"] ?? "",
                        "loginMode": 2,
                    ],
                    cred: cred
                )
            } catch {
                stateLock.withLock { _renewalRetryAt = Date().addingTimeInterval(QQMusicConstants.renewalRetryDelay) }
                return false
            }

            guard let renewed = try? QQMusicAuth.loginResponseToCredentials(data, defaultLoginType: cred.loginType),
                  renewed.credentials["str_musicid"] == cred.id else {
                stateLock.withLock { _renewalRetryAt = Date().addingTimeInterval(QQMusicConstants.renewalRetryDelay) }
                return false
            }

            var next = saved.merging(renewed.credentials) { _, new in new }
            if renewed.credentials["musickeyCreateTime"] == nil, next["keyExpiresIn"] != nil {
                next["musickeyCreateTime"] = String(Int64(Date().timeIntervalSince1970))
            }
            stateLock.withLock {
                _renewalRetryAt = .distantPast
                _cookies = next
                loginValidityCache = nil
            }
            self.onCredentialsRenewed?(next)
            return true
        }
        stateLock.withLock { renewTask = task }
        return await task.value
    }

    func nextRenewalCheckSeconds() -> TimeInterval? {
        let saved = cookies
        guard QQMusicAuth.collectionCredential(from: saved) != nil,
              !(saved["refresh_token"] ?? "").isEmpty || !(saved["refresh_key"] ?? "").isEmpty else {
            return nil
        }
        let now = Date().timeIntervalSince1970
        let created = Double(saved["musickeyCreateTime"] ?? "") ?? 0
        let lifetime = Double(saved["keyExpiresIn"] ?? "") ?? 0
        var due = (created > 0 && lifetime > 0) ? (created + lifetime - QQMusicConstants.renewalLeadSeconds) : (now + 3600)
        let retryAt = stateLock.withLock { _renewalRetryAt.timeIntervalSince1970 }
        if retryAt > due { due = retryAt }
        return min(max(due - now, 60), 3600)
    }

    func collectionOperation(
        module: String,
        method: String,
        params: [String: Any],
        cred: QQCollectionCredential
    ) async throws -> [String: Any] {
        let dev = try await readyDevice()
        do {
            return try await collectionRPC(dev, module: module, method: method, param: params, cred: cred)
        } catch let error as QQMusicRPCError where error.isAuthRequired {
            if await renewCredential(force: true),
               let fresh = collectionCredential(),
               fresh.id == cred.id, fresh.key != cred.key {
                return try await collectionRPC(dev, module: module, method: method, param: params, cred: fresh)
            }
            throw error
        }
    }

    // MARK: - Web ag-1 / AES-GCM Transport (Artist Follow)

    func webArtistCall(method: String, params: [String: Any], cred: QQCollectionCredential) async throws -> [String: Any] {
        do {
            return try await webArtistCallOnce(method: method, params: params, cred: cred)
        } catch let error as QQMusicRPCError where error.isAuthRequired {
            if await renewCredential(force: true),
               let fresh = collectionCredential(),
               fresh.id == cred.id, fresh.key != cred.key {
                return try await webArtistCallOnce(method: method, params: params, cred: fresh)
            }
            throw error
        }
    }

    private func webArtistCallOnce(method: String, params: [String: Any], cred: QQCollectionCredential) async throws -> [String: Any] {
        let currentCookies = cookies
        let extraNames = ["wxuin", "wxopenid", "p_uin", "p_skey", "skey", "eas_sid", "music_ignore_pskey", "login_type"]
        var parts = [cred.cookie, "tmeLoginType=\(cred.loginType)"]
        for k in extraNames {
            if let v = currentCookies[k], !v.isEmpty { parts.append("\(k)=\(v)") }
        }
        let webCookie = parts.joined(separator: "; ")
        let legacyToken = QQMusicHelpers.hash5381(currentCookies["skey"] ?? cred.key)
        let owner: Any = cred.id.count < 14 ? (Int(cred.id) ?? 0) : cred.id

        let bodyObj: [String: Any] = [
            "comm": [
                "cv": 4747474, "ct": 24, "format": "json", "inCharset": "utf-8", "outCharset": "utf-8",
                "notice": 0, "platform": "yqq.json", "needNewCode": 1, "uin": owner,
                "g_tk": legacyToken, "g_tk_new_20200303": QQMusicHelpers.hash5381(cred.key),
            ],
            "req_0": ["module": "Concern.ConcernSystemServer", "method": method, "param": params],
        ]
        let bodyBytes = try JSONSerialization.data(withJSONObject: bodyObj)
        var nonceBytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, nonceBytes.count, &nonceBytes)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(bodyBytes, using: SymmetricKey(data: QQMusicConstants.webGCMKey), nonce: nonce)
        guard let combined = sealed.combined else {
            throw QQMusicRPCError.invalidResponse("AES-GCM seal failed")
        }

        let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sign = Self.webSignature(bodyBytes)
        let urlString = "\(QQMusicConstants.webMusicuURL)?\(QQMusicHelpers.queryString([("_", String(tsMs)), ("encoding", "ag-1"), ("sign", sign)]))"
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(QQMusicConstants.macChromeUA, forHTTPHeaderField: "User-Agent")
        request.setValue(webCookie, forHTTPHeaderField: "Cookie")
        request.httpBody = Data(combined.base64EncodedString().utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderRequestError.network }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderRequestError.httpStatus(http.statusCode, "")
        }
        let mask = QQMusicConstants.webRespMask
        var decoded = Data(capacity: data.count)
        for (i, byte) in data.enumerated() {
            decoded.append(byte ^ mask[i % mask.count])
        }
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: decoded, as: UTF8.self)) else {
            throw QQMusicRPCError.invalidResponse("QQ Music \(method)")
        }
        return try checkRPC(json, method: method)
    }

    // MARK: - Base HTTP Helpers

    func httpGetText(
        _ urlString: String,
        referer: String = "https://y.qq.com/",
        cookie: String? = nil,
        ua: String = QQMusicConstants.mobileUA,
        timeout: TimeInterval = 20
    ) async throws -> String {
        guard let url = URL(string: urlString) else { throw ProviderRequestError.network }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(cookie ?? "uin=0; qqmusic_fromtag=66", forHTTPHeaderField: "Cookie")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderRequestError.network }
        guard http.statusCode == 200 else { throw ProviderRequestError.httpStatus(http.statusCode, "") }
        return String(decoding: data, as: UTF8.self)
    }

    func httpGet(
        _ urlString: String,
        referer: String = "https://y.qq.com/",
        cookie: String? = nil
    ) async throws -> [String: Any] {
        let text = try await httpGetText(urlString, referer: referer, cookie: cookie)
        guard let json = QQMusicHelpers.parseJSONText(text) else {
            throw QQMusicRPCError.invalidResponse("QQ JSON decode error")
        }
        return json
    }

    func musicu(
        _ payload: [String: Any],
        cookie: String? = nil,
        timeout: TimeInterval = 10,
        ua: String = QQMusicConstants.musicuUA
    ) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: QQMusicConstants.musicuURL)!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        if let cookie, !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderRequestError.network }
        guard http.statusCode == 200 else { throw ProviderRequestError.httpStatus(http.statusCode, "") }
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: data, as: UTF8.self)) else {
            throw QQMusicRPCError.invalidResponse("QQ musicu decode error")
        }
        return json
    }

    func postForm(
        _ urlString: String,
        body: [String: String],
        referer: String = "https://y.qq.com/",
        cookie: String? = nil
    ) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw ProviderRequestError.network }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(QQMusicConstants.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(cookie ?? "uin=0; qqmusic_fromtag=66", forHTTPHeaderField: "Cookie")
        let encoded = body.map { "\(QQMusicHelpers.percentEncode($0.key))=\(QQMusicHelpers.percentEncode($0.value))" }.joined(separator: "&")
        request.httpBody = Data(encoded.utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderRequestError.network }
        guard http.statusCode == 200 else { throw ProviderRequestError.httpStatus(http.statusCode, "") }
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: data, as: UTF8.self)) else {
            throw QQMusicRPCError.invalidResponse("QQ form decode error")
        }
        return json
    }

    func operation(module: String, method: String, param: [String: Any]) async throws -> [String: Any] {
        let currentCookies = cookies
        let json = try await musicu([
            "comm": ["ct": 24, "cv": 0, "uin": QQMusicHelpers.int(QQMusicAuth.uin(of: currentCookies)), "g_tk": QQMusicAuth.gtk(of: currentCookies), "platform": "yqq"],
            "req_1": ["module": module, "method": method, "param": param],
        ], cookie: QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: true), timeout: 20)
        guard let block = json["req_1"] as? [String: Any],
              let data = block["data"] as? [String: Any] else {
            throw QQMusicRPCError.invalidResponse("Missing operation response")
        }
        for val in [json["code"], block["code"], data["retCode"]] {
            if let code = QQMusicHelpers.optionalInt(val), code != 0 {
                throw QQMusicRPCError.server("QQ 音乐操作失败（\(code)），请检查登录状态后重试", code: code)
            }
        }
        return data
    }

    // MARK: - Session Validity & Profile

    func sessionValidity(for credentials: [String: String]) async -> MusicAccountValidity {
        guard let cred = QQMusicAuth.collectionCredential(from: credentials) else { return .invalid }
        do {
            let dev = try await readyDevice()
            _ = try await collectionRPC(
                dev,
                module: "music.individuation.ListenReportSvr",
                method: "GetRank",
                param: ["type": 1, "uin": "", "version": "v2", "token": ""],
                cred: cred
            )
            return .valid
        } catch let error as QQMusicRPCError where error.isAuthRequired {
            return .invalid
        } catch {
            return .unknown
        }
    }

    func fetchProfile(for creds: [String: String]) async throws -> PlatformProfile {
        let uid = QQMusicAuth.uin(of: creds)
        guard !uid.isEmpty, uid != "0" else {
            throw QQMusicRPCError.authRequired("QQ 登录信息无效")
        }
        var nick: String?
        var logo: String?

        if let cred = QQMusicAuth.collectionCredential(from: creds) {
            for target in [cred.encryptedID, cred.id] where !target.isEmpty {
                do {
                    let dev = try await readyDevice()
                    let data = try await collectionRPC(
                        dev,
                        module: "music.UnifiedHomepage.UnifiedHomepageSrv",
                        method: "GetHomepageHeader",
                        param: ["uin": target, "IsQueryTabDetail": 0],
                        cred: cred
                    )
                    if let info = data["Info"] as? [String: Any],
                       let base = info["BaseInfo"] as? [String: Any],
                       let n = QQMusicAuth.usableNickname(QQMusicHelpers.str(base["Name"])) {
                        nick = n
                        let bigAvatar = QQMusicHelpers.str(base["BigAvatar"])
                        let avatar = bigAvatar.isEmpty ? QQMusicHelpers.str(base["Avatar"]) : bigAvatar
                        logo = QQMusicAuth.avatarURL(in: ["logo": avatar])
                        break
                    }
                } catch {}
            }
        }

        if nick == nil || logo == nil {
            do {
                let json = try await musicu([
                    "comm": ["ct": 24, "cv": 0, "uin": QQMusicHelpers.int(uid), "format": "json"],
                    "req_0": ["module": "music.UserInfo.userInfoServer", "method": "GetLoginUserInfo", "param": [:]],
                ], cookie: QQMusicAuth.cookieHeader(from: creds, includeCompatUIN: true), timeout: 20, ua: QQMusicConstants.chromeUA)
                if let rpc = json["req_0"] as? [String: Any],
                   QQMusicHelpers.optionalInt(rpc["code"]) == 0,
                   let data = rpc["data"] as? [String: Any],
                   let info = data["info"] as? [String: Any] {
                    nick = nick ?? QQMusicAuth.usableNickname(QQMusicHelpers.str(info["nick"]))
                        ?? QQMusicAuth.usableNickname(QQMusicHelpers.str(info["nickname"]))
                    logo = logo ?? QQMusicAuth.avatarURL(in: info)
                }
            } catch {}
        }

        if nick == nil || logo == nil {
            do {
                let url = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(uid)&reqfrom=1&g_tk=\(QQMusicAuth.gtk(of: creds))&loginUin=\(uid)&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
                let json = try await httpGet(url, cookie: QQMusicAuth.cookieHeader(from: creds, includeCompatUIN: true))
                if QQMusicHelpers.optionalInt(json["code"]) == 0,
                   let data = json["data"] as? [String: Any],
                   let creator = data["creator"] as? [String: Any] {
                    nick = nick ?? QQMusicAuth.usableNickname(QQMusicHelpers.str(creator["nick"]))
                        ?? QQMusicAuth.usableNickname(QQMusicHelpers.str(creator["nickname"]))
                    logo = logo ?? QQMusicAuth.avatarURL(in: creator)
                }
            } catch {}
        }

        let resolvedNick = nick ?? QQMusicAuth.fallbackNickname(from: creds)
        var resolvedLogo = logo ?? creds["logo"] ?? creds["avatar"]
        if (resolvedLogo ?? "").isEmpty, !QQMusicAuth.isWeChatLogin(creds), uid.allSatisfy(\.isNumber) {
            resolvedLogo = "https://q.qlogo.cn/headimg_dl?dst_uin=\(uid)&spec=640"
        }
        return PlatformProfile(userID: uid, nickname: resolvedNick, avatarURL: resolvedLogo?.isEmpty == true ? nil : resolvedLogo)
    }

    func fetchMembershipResponse(for creds: [String: String]) async throws -> [String: Any] {
        let uid = QQMusicAuth.uin(of: creds)
        guard !uid.isEmpty, uid != "0" else { return [:] }
        return try await musicu([
            "comm": ["ct": 24, "cv": 0, "uin": QQMusicHelpers.int(uid), "format": "json"],
            "req_0": ["module": "VipLogin.VipLoginInter", "method": "vip_login_base", "param": [:]],
        ], cookie: QQMusicAuth.cookieHeader(from: creds, includeCompatUIN: true), timeout: 20, ua: QQMusicConstants.chromeUA)
    }

    // MARK: - Playback: Detail, VKey & CDN Probe

    struct VKeyResource: Sendable {
        let url: String
        let title: String?
        let verified: Bool
        let verifiedQuality: AudioQuality?
        let isEncrypted: Bool
        let ekey: String?
    }

    struct VKeyAnswer: Sendable {
        let resource: VKeyResource?
        let refusal: QQPlaybackRefusal?
        let loginIgnored: Bool
    }

    struct PlaybackCandidate: Sendable {
        let url: String
        let br: String
        let quality: AudioQuality
        let title: String?
        let isEncrypted: Bool
        let ekey: String?
        let fileSize: Int?
        let durationSeconds: Double?
    }

    struct PlaybackResolution: Sendable {
        let result: PlaybackCandidate?
        let refusal: QQPlaybackRefusal?
        let loginIgnored: Bool
    }

    func songDetail(songmid: String) async -> QQSongDetailInfo? {
        let currentCookies = cookies
        let loggedIn = QQMusicAuth.isLoggedIn(currentCookies)
        let currentUIN = loggedIn ? QQMusicAuth.uin(of: currentCookies) : "0"
        let cacheKey = "\(currentUIN)|\(songmid)"
        if let hit = stateLock.withLock({ detailCache[cacheKey] }), hit.exp > Date() {
            return hit.val
        }
        do {
            let json = try await musicu([
                "comm": ["ct": 24, "cv": 0, "uin": currentUIN],
                "songinfo": [
                    "module": "music.pf_song_detail_svr",
                    "method": "get_song_detail_yqq",
                    "param": ["song_mid": songmid],
                ],
            ], cookie: loggedIn ? QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: true) : nil)
            guard let songinfo = json["songinfo"] as? [String: Any],
                  let data = songinfo["data"] as? [String: Any],
                  let track = data["track_info"] as? [String: Any],
                  let file = track["file"] as? [String: Any] else { return nil }
            var sizes: [String: Double] = [:]
            for f in ["size_hires", "size_flac", "size_320mp3", "size_128mp3", "size_96aac"] {
                if let n = QQMusicHelpers.double(file[f]) { sizes[f] = n }
            }
            if let sizeNew = file["size_new"] as? [Any] {
                let mapped: [(String, Int)] = [("size_master", 0), ("size_atmos_2", 1), ("size_atmos_51", 2)]
                for (key, idx) in mapped where idx < sizeNew.count {
                    if let n = QQMusicHelpers.double(sizeNew[idx]) { sizes[key] = n }
                }
            }
            let mediaMid = QQMusicHelpers.str(file["media_mid"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = QQSongDetailInfo(
                mediaMid: mediaMid.isEmpty ? nil : mediaMid,
                duration: QQMusicHelpers.double(track["interval"]),
                fileSizes: sizes
            )
            stateLock.withLock {
                let now = Date()
                if detailCache.count >= Self.maxCacheEntries {
                    detailCache = detailCache.filter { $0.value.exp > now }
                    while detailCache.count >= Self.maxCacheEntries,
                          let oldest = detailCache.min(by: { $0.value.exp < $1.value.exp })?.key {
                        detailCache.removeValue(forKey: oldest)
                    }
                }
                detailCache[cacheKey] = (val, now.addingTimeInterval(30 * 60))
            }
            return val
        } catch {
            return nil
        }
    }

    private func definitelyLacks(_ detail: QQSongDetailInfo?, br: String) -> Bool {
        guard let detail, br != "M500", br != "C400",
              let spec = QQAudioBRSpec.all[br],
              let size = detail.fileSizes[spec.sizeKey] else { return false }
        return size <= 0
    }

    private static func qqCDNBases(sips: [String]) -> [String] {
        let fallbacks = [
            "https://isure.stream.qqmusic.qq.com/",
            "https://dl.stream.qqmusic.qq.com/",
            "https://ws.stream.qqmusic.qq.com/",
            "https://streamoc.music.tc.qq.com/",
        ]
        var out: [String] = []
        var seen = Set<String>()
        for raw in sips + fallbacks {
            var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty else { continue }
            if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
                base = "https://" + base
            }
            if base.hasPrefix("http://"), let host = URL(string: base)?.host {
                let isIP = host.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
                if !isIP { base = "https://" + base.dropFirst(7) }
            }
            if !base.hasSuffix("/") { base += "/" }
            let key = base.lowercased()
            if seen.insert(key).inserted { out.append(base) }
        }
        return out
    }

    private struct ProbeCandidate: Sendable {
        let base: String?
        let address: String
        let file: String
        let title: String?
        let ekey: String
    }

    private enum ProbeResult: Sendable {
        case playable(Data)
        case forbidden
        case indeterminate
    }

    private func probeAudioURL(_ address: String) async -> ProbeResult {
        guard let url = URL(string: address) else { return .forbidden }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        request.setValue(QQMusicConstants.firefoxUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .indeterminate }
            if [403, 404, 410, 451].contains(http.statusCode) { return .forbidden }
            guard http.statusCode == 200 || http.statusCode == 206 else { return .indeterminate }
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if ct.contains("text/html") || ct.contains("application/json") { return .forbidden }
            guard !data.isEmpty else { return .indeterminate }
            return .playable(data.prefix(2048))
        } catch {
            return .indeterminate
        }
    }

    private static func refusedFiles(outcomes: [(ProbeCandidate, ProbeResult)], candidates: [ProbeCandidate]) -> Set<String> {
        var refusals: [String: Int] = [:]
        var hostCount: [String: Int] = [:]
        for c in candidates { hostCount[c.file, default: 0] += 1 }
        for (cand, res) in outcomes {
            if case .forbidden = res { refusals[cand.file, default: 0] += 1 }
        }
        var out = Set<String>()
        for (file, count) in refusals where count >= min(2, hostCount[file] ?? 1) {
            out.insert(file)
        }
        return out
    }

    private func raceProbes(_ candidates: [ProbeCandidate]) async -> (winner: (ProbeCandidate, Data)?, outcomes: [(ProbeCandidate, ProbeResult)]) {
        guard !candidates.isEmpty else { return (nil, []) }
        let files = Set(candidates.map(\.file))
        return await withTaskGroup(of: (Int, ProbeResult)?.self) { group in
            for (idx, cand) in candidates.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    let res = await self.probeAudioURL(cand.address)
                    return (idx, res)
                }
            }
            var outcomes: [(ProbeCandidate, ProbeResult)] = []
            var answered = Set<Int>()
            var deadlineAdded = false

            while let next = await group.next() {
                guard let (idx, res) = next else { continue }
                if idx == -1 {
                    // 1-second grace deadline after all files refused
                    let expiry = Date().addingTimeInterval(10 * 60)
                    stateLock.withLock {
                        for (i, c) in candidates.enumerated() where !answered.contains(i) {
                            if let base = c.base { slowHosts[base] = expiry }
                        }
                    }
                    group.cancelAll()
                    return (nil, outcomes)
                }
                answered.insert(idx)
                let cand = candidates[idx]
                if case .playable(let header) = res {
                    group.cancelAll()
                    return ((cand, header), outcomes)
                }
                outcomes.append((cand, res))
                if answered.count == candidates.count {
                    group.cancelAll()
                    return (nil, outcomes)
                }
                if case .forbidden = res, !deadlineAdded {
                    let ref = Self.refusedFiles(outcomes: outcomes, candidates: candidates)
                    if files.isSubset(of: ref) {
                        deadlineAdded = true
                        group.addTask {
                            try? await Task.sleep(for: .seconds(1))
                            return (-1, .indeterminate)
                        }
                    }
                }
            }
            return (nil, outcomes)
        }
    }

    private func vkeyResult(songmid: String, mediaMid: String, br: String) async -> VKeyAnswer {
        let spec = QQAudioBRSpec.all[br] ?? QQAudioBRSpec(
            prefix: br,
            ext: (br.hasPrefix("F") || br == "RS01") ? "flac" : (br.hasPrefix("C") ? "m4a" : "mp3"),
            encrypted: false,
            sizeKey: "",
            tier: .standard,
            nominalBitrate: 128_000
        )
        let currentCookies = cookies
        let loggedIn = QQMusicAuth.isLoggedIn(currentCookies)
        let currentUIN = loggedIn ? QQMusicAuth.uin(of: currentCookies) : "0"
        let currentKey = loggedIn ? QQMusicAuth.loginKey(of: currentCookies) : ""
        let guid = deviceGuid()
        let pref = mediaMid.isEmpty ? songmid : mediaMid

        var filenames: [String] = []
        for fn in [
            "\(spec.prefix)\(songmid)\(pref).\(spec.ext)",
            "\(spec.prefix)\(pref).\(spec.ext)",
            "\(spec.prefix)\(songmid)\(songmid).\(spec.ext)",
            "\(spec.prefix)\(songmid).\(spec.ext)",
        ] where !filenames.contains(fn) {
            filenames.append(fn)
        }

        var comm: [String: Any] = [
            "uin": QQMusicHelpers.int(currentUIN),
            "format": "json",
            "ct": currentKey.isEmpty ? 24 : 19,
            "cv": 0,
            "g_tk": QQMusicAuth.gtk(of: currentCookies),
        ]
        if !currentKey.isEmpty { comm["authst"] = currentKey }
        if spec.encrypted { comm["tmeAppID"] = "qqmusic" }

        let req0: [String: Any] = spec.encrypted
            ? [
                "module": "music.vkey.GetEVkey",
                "method": "CgiGetEVkey",
                "param": [
                    "filename": filenames,
                    "guid": guid,
                    "songmid": Array(repeating: songmid, count: filenames.count),
                    "songtype": Array(repeating: 1, count: filenames.count),
                    "uin": currentUIN,
                    "loginflag": loggedIn ? 1 : 0,
                    "platform": "20",
                ],
            ]
            : [
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": [
                    "filename": filenames,
                    "guid": guid,
                    "songmid": Array(repeating: songmid, count: filenames.count),
                    "songtype": Array(repeating: 0, count: filenames.count),
                    "uin": currentUIN,
                    "loginflag": loggedIn ? 1 : 0,
                    "platform": "20",
                ],
            ]

        let payload: [String: Any] = [
            "comm": comm,
            "req_0": req0,
        ]

        let cookieHeader = loggedIn ? QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: true) : "uin=0; qqmusic_fromtag=66"

        let data: Data
        let response: URLResponse
        do {
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            var request: URLRequest
            if spec.encrypted {
                request = URLRequest(url: URL(string: QQMusicConstants.musicuURL)!)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = bodyData
            } else {
                let encoded = QQMusicHelpers.percentEncode(String(decoding: bodyData, as: UTF8.self))
                request = URLRequest(url: URL(string: "\(QQMusicConstants.musicuURL)?format=json&data=\(encoded)")!)
                request.httpMethod = "GET"
            }
            request.timeoutInterval = 8
            request.setValue(QQMusicConstants.firefoxUA, forHTTPHeaderField: "User-Agent")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            (data, response) = try await session.data(for: request)
        } catch {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .http(0)), loginIgnored: false)
        }

        guard let http = response as? HTTPURLResponse else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .http(0)), loginIgnored: false)
        }
        guard http.statusCode == 200 else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .http(http.statusCode)), loginIgnored: false)
        }
        guard let json = QQMusicHelpers.parseJSONText(String(decoding: data, as: UTF8.self)) else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .invalidResponse), loginIgnored: false)
        }
        let req = json["req_0"] as? [String: Any]
        for c in [QQMusicHelpers.int(json["code"]), QQMusicHelpers.int(req?["code"])] where c != 0 {
            let exp = QQMusicConstants.expiredCodes.contains(c)
            let refusal = (exp && loggedIn) ? QQPlaybackRefusal(kind: .loginExpired) : QQPlaybackRefusal(kind: .refused(c))
            return VKeyAnswer(resource: nil, refusal: refusal, loginIgnored: exp && loggedIn)
        }
        guard let reqData = req?["data"] as? [String: Any],
              let infos = reqData["midurlinfo"] as? [[String: Any]] else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .invalidResponse), loginIgnored: false)
        }
        let playable = infos.filter { !QQMusicHelpers.str($0["purl"]).isEmpty }
        if playable.isEmpty {
            let code = infos.compactMap { QQMusicHelpers.optionalInt($0["result"]) }.first(where: { $0 != 0 }) ?? 0
            let echoed = reqData["uin"].map { QQMusicHelpers.str($0) }
            let ignored = loggedIn && !currentKey.isEmpty && (echoed == "" || echoed == "0")
            let refusal: QQPlaybackRefusal
            if ignored {
                refusal = .init(kind: .loginUnrecognized)
            } else if code == 0 || code == 104003 {
                refusal = .init(kind: loggedIn ? .needsMembership : .needsLogin)
            } else {
                refusal = .init(kind: .refused(code))
            }
            return VKeyAnswer(resource: nil, refusal: refusal, loginIgnored: ignored)
        }

        let now = Date()
        let activeSlowHosts: Set<String> = stateLock.withLock {
            slowHosts = slowHosts.filter { $0.value > now }
            return Set(slowHosts.keys)
        }
        let sips = (reqData["sip"] as? [String]) ?? []
        let allBases = Self.qqCDNBases(sips: sips)
        let activeBases = allBases.filter { !activeSlowHosts.contains($0) }
        let cdnBases = activeBases.isEmpty ? allBases : activeBases

        var candidates: [ProbeCandidate] = []
        for info in playable {
            let purl = QQMusicHelpers.str(info["purl"])
            let ekey = QQMusicHelpers.str(info["ekey"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = QQMusicHelpers.str(QQMusicHelpers.firstDefined(
                info["quality_name"], info["qualityName"], reqData["quality_name"], reqData["qualityName"]
            ))
            let title = rawTitle.isEmpty ? nil : rawTitle
            if purl.hasPrefix("http") {
                let file = URL(string: purl)?.lastPathComponent ?? purl
                candidates.append(.init(base: nil, address: purl, file: file, title: title, ekey: ekey))
                continue
            }
            let suffix = purl.hasPrefix("/") ? String(purl.dropFirst()) : purl
            for base in cdnBases {
                let addr = base + suffix
                let file = URL(string: addr)?.lastPathComponent ?? addr
                candidates.append(.init(base: base, address: addr, file: file, title: title, ekey: ekey))
            }
        }
        guard !candidates.isEmpty else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .invalidResponse), loginIgnored: false)
        }

        let checksPlainFlac = !spec.encrypted && (br == "RS01" || br == "F000")
        func isEncryptedCandidate(_ cand: ProbeCandidate) -> Bool {
            if spec.encrypted || !cand.ekey.isEmpty { return true }
            let ext = (cand.file as NSString).pathExtension.lowercased()
            return EncryptedAudio.encryptedExtensions.contains(ext)
        }
        func makeResource(_ cand: ProbeCandidate, header: Data) -> VKeyResource {
            if let base = cand.base {
                stateLock.withLock { rememberedHost = (base, Date().addingTimeInterval(30 * 60)) }
            }
            let enc = isEncryptedCandidate(cand)
            let vq = (!enc && checksPlainFlac) ? QQMusicHelpers.parseFlacTier(header) : nil
            return VKeyResource(
                url: cand.address,
                title: cand.title,
                verified: true,
                verifiedQuality: vq,
                isEncrypted: enc,
                ekey: cand.ekey.isEmpty ? nil : cand.ekey
            )
        }

        var remaining = candidates
        var outcomes: [(ProbeCandidate, ProbeResult)] = []
        let remembered = stateLock.withLock { rememberedHost }
        if let remembered, remembered.exp > now, let fast = candidates.first(where: { $0.base == remembered.base }) {
            // Fast path: once a healthy QQ CDN host is remembered and we don't need to probe
            // plain-FLAC sample rate headers, return immediately without an extra HTTP round-trip.
            if !checksPlainFlac {
                let enc = isEncryptedCandidate(fast)
                return VKeyAnswer(
                    resource: VKeyResource(
                        url: fast.address,
                        title: fast.title,
                        verified: true,
                        verifiedQuality: nil,
                        isEncrypted: enc,
                        ekey: fast.ekey.isEmpty ? nil : fast.ekey
                    ),
                    refusal: nil,
                    loginIgnored: false
                )
            }
            let first = candidates.filter { $0.base == remembered.base }
            remaining = candidates.filter { $0.base != remembered.base }
            let race = await raceProbes(first)
            if let winner = race.winner {
                return VKeyAnswer(resource: makeResource(winner.0, header: winner.1), refusal: nil, loginIgnored: false)
            }
            stateLock.withLock { rememberedHost = nil }
            outcomes.append(contentsOf: race.outcomes)
        }

        let race = await raceProbes(remaining)
        if let winner = race.winner {
            return VKeyAnswer(resource: makeResource(winner.0, header: winner.1), refusal: nil, loginIgnored: false)
        }
        outcomes.append(contentsOf: race.outcomes)

        let ref = Self.refusedFiles(outcomes: outcomes, candidates: candidates)
        guard let fb = candidates.first(where: { !ref.contains($0.file) }) else {
            return VKeyAnswer(resource: nil, refusal: .init(kind: .fileMissing), loginIgnored: false)
        }
        let fbEnc = isEncryptedCandidate(fb)
        return VKeyAnswer(
            resource: VKeyResource(
                url: fb.address,
                title: fb.title,
                verified: false,
                verifiedQuality: nil,
                isEncrypted: fbEnc,
                ekey: fb.ekey.isEmpty ? nil : fb.ekey
            ),
            refusal: nil,
            loginIgnored: false
        )
    }

    private func vkeyResource(songmid: String, mediaMid: String, br: String) async -> VKeyAnswer {
        let key = "\(uin)|\(loginKey)|\(songmid)|\(mediaMid)|\(br)"
        if let hit = stateLock.withLock({ vkeyCache[key] }), hit.exp > Date() {
            return hit.val
        }
        let answer = await vkeyResult(songmid: songmid, mediaMid: mediaMid, br: br)
        let ttl: TimeInterval
        if let res = answer.resource {
            ttl = res.verified ? 10 * 60 : 0
        } else if let ref = answer.refusal, ref.isDefinite {
            ttl = 60
        } else {
            ttl = 0
        }
        if ttl > 0 {
            stateLock.withLock {
                let now = Date()
                if vkeyCache.count >= Self.maxCacheEntries {
                    vkeyCache = vkeyCache.filter { $0.value.exp > now }
                    while vkeyCache.count >= Self.maxCacheEntries,
                          let oldest = vkeyCache.min(by: { $0.value.exp < $1.value.exp })?.key {
                        vkeyCache.removeValue(forKey: oldest)
                    }
                }
                vkeyCache[key] = (answer, now.addingTimeInterval(ttl))
            }
        }
        return answer
    }

    private func playbackOnce(songmid: String, mediaMid: String?, quality: AudioQuality, knownDuration: TimeInterval = 0) async -> PlaybackResolution {
        // Fetch songDetail upfront (cached 30 min) when requesting high/master tiers or missing
        // mediaMid so `definitelyLacks` immediately skips non-existent Master/Atmos/Hi-Res tiers
        // instead of burning 2–3 futile GetEVkey RPC round-trips.
        let needsDetailUpfront = (mediaMid == nil || mediaMid?.isEmpty == true)
            || quality == .jymaster || quality == .sky || quality == .hires || quality == .jyeffect
        var detail: QQSongDetailInfo?
        var detailTask: Task<QQSongDetailInfo?, Never>?
        if needsDetailUpfront {
            detail = await songDetail(songmid: songmid)
        } else {
            detailTask = Task { await self.songDetail(songmid: songmid) }
        }
        let resolvedMid = (mediaMid?.isEmpty == false ? mediaMid : nil) ?? detail?.mediaMid ?? songmid
        var best: PlaybackCandidate?
        var refusal: QQPlaybackRefusal?
        var loginIgnored = false
        var firstTried = false

        for br in QQAudioBRSpec.fallbackBRs(for: quality, loggedIn: isLoggedIn) {
            if firstTried, let task = detailTask {
                detail = await task.value
                detailTask = nil
            }
            if definitelyLacks(detail, br: br) { continue }
            firstTried = true
            let answer = await vkeyResource(songmid: songmid, mediaMid: resolvedMid, br: br)
            guard let resource = answer.resource else {
                refusal = QQPlaybackRefusal.moreTelling(refusal, answer.refusal)
                loginIgnored = loginIgnored || answer.loginIgnored
                continue
            }
            guard let q = QQAudioBRSpec.quality(ofBR: br, verified: resource.verifiedQuality, requested: quality) else {
                continue
            }
            if detail == nil, knownDuration <= 0, let task = detailTask {
                detail = await task.value
                detailTask = nil
            }
            let sizeKey = QQAudioBRSpec.all[br]?.sizeKey ?? ""
            let fileSize = detail?.fileSizes[sizeKey].flatMap { $0 > 0 ? Int($0) : nil }
            let cand = PlaybackCandidate(
                url: resource.url,
                br: br,
                quality: q,
                title: resource.title,
                isEncrypted: resource.isEncrypted,
                ekey: resource.ekey,
                fileSize: fileSize,
                durationSeconds: detail?.duration
            )
            let rank = QQMusicConstants.tiers.firstIndex(of: q) ?? -1
            let bestRank = best.flatMap { QQMusicConstants.tiers.firstIndex(of: $0.quality) } ?? -1
            if best == nil || rank > bestRank { best = cand }
            if br == "RS01" && !resource.isEncrypted && q != .hires { continue }
            if br == "F000" && !resource.isEncrypted && q != .lossless && q != .hires { continue }
            detailTask?.cancel()
            return PlaybackResolution(result: best, refusal: nil, loginIgnored: false)
        }
        detailTask?.cancel()
        return PlaybackResolution(result: best, refusal: best == nil ? refusal : nil, loginIgnored: loginIgnored)
    }

    func resolvePlayback(songmid: String, mediaMid: String?, quality: AudioQuality, knownDuration: TimeInterval = 0) async -> PlaybackResolution {
        let first = await playbackOnce(songmid: songmid, mediaMid: mediaMid, quality: quality, knownDuration: knownDuration)
        if first.result != nil || !first.loginIgnored { return first }
        var reason = first.refusal
        if case .loginUnrecognized = reason?.kind {
            let currentCookies = cookies
            let cred = QQMusicAuth.collectionCredential(from: currentCookies)
            let cached = stateLock.withLock { loginValidityCache }
            let validity: MusicAccountValidity
            if let cached, cached.key == cred?.key, cached.exp > Date() {
                validity = cached.val
            } else {
                validity = await sessionValidity(for: currentCookies)
                if validity != .unknown, let cred {
                    stateLock.withLock { loginValidityCache = (cred.key, validity, Date().addingTimeInterval(5 * 60)) }
                }
            }
            if validity == .valid {
                return PlaybackResolution(result: nil, refusal: .init(kind: .needsMembership), loginIgnored: false)
            }
            if validity == .invalid {
                reason = .init(kind: .loginExpired)
            } else {
                return first
            }
        }
        let shouldRenew = stateLock.withLock { () -> Bool in
            if Date().timeIntervalSince(_playbackRenewalAt) >= QQMusicConstants.playbackRenewalInterval {
                _playbackRenewalAt = Date()
                return true
            }
            return false
        }
        if shouldRenew, await renewCredential(force: true) {
            return await playbackOnce(songmid: songmid, mediaMid: mediaMid, quality: quality, knownDuration: knownDuration)
        }
        return PlaybackResolution(result: nil, refusal: reason, loginIgnored: false)
    }
}
