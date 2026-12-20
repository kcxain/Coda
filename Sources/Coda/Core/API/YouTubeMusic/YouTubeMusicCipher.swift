import Foundation

// Pure-Swift deterministic YouTube Music media cipher, signature decoder,
// URL validator, xtags parser, and CoreAudio-compatible stream selector.
// Ported from CodaPlugins/youtube-music/src/{media-n,media-signature,base64,envelope,media-url,audio-tags,formats,delivery,audio}.ts.
// ZERO JavaScriptCore, ZERO WebKit.

enum YouTubeMusicCipher {
    static let supportedSTS = 20796

    private static let mediaNRegex = try! NSRegularExpression(pattern: #"(?:^|&)n=([A-Za-z0-9_-]{17,20})(?=&|$)"#)
    private static let validMediaURLRegex = try! NSRegularExpression(
        pattern: #"^https://(?:[a-z0-9-]+\.)+googlevideo\.com/videoplayback\?[^"'\s#\\\x00-\x1f\x7f]+$"#,
        options: .caseInsensitive
    )
    private static let xtagsPlainRegex = try! NSRegularExpression(pattern: #"^[a-zA-Z][\w-]*=[^=]"#)
    private static let aacCodecRegex = try! NSRegularExpression(pattern: #"^mp4a\.40\.(?:2|5|29)$"#)
    private static let videoCodecRegex = try! NSRegularExpression(pattern: #"^(?:avc[13]|av01|vp0?9|hvc1|hev1)(?:\.[a-z\d]+)*$"#)
    private static let ageBotRegex = try! NSRegularExpression(
        pattern: #"verify your age|confirm your age|confirm (?:you['’]re|you are) not a bot|verify (?:that )?you(?:['’]re| are) (?:human|not a robot)|年龄|年齡|机器人|機器人|人机验证|人機驗證"#,
        options: .caseInsensitive
    )
    private static let regionRegex = try! NSRegularExpression(pattern: #"country|region|territor|地区|地區|国家|國家"#, options: .caseInsensitive)
    private static let notFoundRegex = try! NSRegularExpression(pattern: #"not found|removed|已移除|已删除|已刪除"#, options: .caseInsensitive)
    private static let noMembershipRegex = try! NSRegularExpression(
        pattern: #"\bno (?:premium|subscription|membership) (?:is )?required|(?:不需要|无需|無需).{0,12}(?:会员|會員|premium)"#,
        options: .caseInsensitive
    )
    private static let premiumExactRegex = try! NSRegularExpression(pattern: #"^(?:youtube (?:music )?)?premium[.!]?$"#, options: .caseInsensitive)
    private static let premiumOnlyRegex = try! NSRegularExpression(pattern: #"\bonly (?:available|playable) with (?:a )?(?:youtube (?:music )?)?premium\b"#, options: .caseInsensitive)
    private static let premiumKeywordRegex = try! NSRegularExpression(
        pattern: #"\b(?:members?[- ]only|only (?:available )?(?:to|for) (?:\w+ ){0,4}(?:members|subscribers)|(?:premium|subscription|membership) (?:is )?required|requires? (?:a |an )?(?:youtube (?:music )?)?(?:premium|membership|subscription))\b"#,
        options: .caseInsensitive
    )
    private static let premiumZHRegex = try! NSRegularExpression(
        pattern: #"(?:仅限|僅限|需要|仅供|僅供|只有|必须|必須).{0,18}(?:会员|會員|Premium|订阅者|訂閱者)|(?:会员|會員|Premium)(?:专享|專享|限定|专属|專屬)"#,
        options: .caseInsensitive
    )
    private static let signInRegex = try! NSRegularExpression(pattern: #"sign in|登录|登入"#, options: .caseInsensitive)

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    // MARK: - Media `n` Parameter Normalization (Player 6a2b8527, STS 20796)

    private static let nLayouts: [Int: (first: Int, order: [Int])] = [
        17: (12, [2, 3, 0, 16, 15, 12, 11, 10, 9, 8, 5, 4, 1]),
        18: (11, [5, 4, 3, 2, 0, 16, 15, 14, 12, 11, 10, 8, 7, 6]),
        19: (10, [1, 0, 18, 17, 16, 14, 13, 12, 11, 10, 9, 4, 5, 6, 2]),
        20: (7, [14, 13, 12, 11, 10, 9, 8, 15, 6, 3, 0, 19, 18, 17, 16, 7]),
    ]
    private static let digitsFirst = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_".utf8)
    private static let lettersFirst = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
    private static let b64Alphabet = lettersFirst

    private static func decodePass(_ text: [UInt8], alphabet: [UInt8], initialOffsets: [Int]) -> [UInt8]? {
        var offsets = initialOffsets
        var result: [UInt8] = []
        result.reserveCapacity(text.count)
        for i in 0..<text.count {
            guard let index = alphabet.firstIndex(of: text[i]) else { return nil }
            let j = i % offsets.count
            let rank = (index + 64 - offsets[j]) % 64
            offsets[j] = rank
            result.append(alphabet[rank])
        }
        return result
    }

    static func normalizeMediaN(_ url: String, cache: inout [String: String]) -> String {
        guard let qIndex = url.firstIndex(of: "?") else { return url }
        let queryStart = url.index(after: qIndex)
        let query = String(url[queryStart...])
        guard let match = mediaNRegex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
              let fullRange = Range(match.range, in: query),
              let valueRange = Range(match.range(at: 1), in: query) else {
            return url
        }
        let input = String(query[valueRange])
        let value: String
        if let cached = cache[input] {
            value = cached
        } else {
            guard let layout = nLayouts[input.count] else { return url }
            let bytes = Array(input.utf8)
            let split = layout.first + 1
            var rotated = Array(bytes[split...]) + Array(bytes[..<split])
            rotated.reverse()
            guard let a = decodePass(rotated, alphabet: digitsFirst, initialOffsets: [31, 22, 32, 63]),
                  let b = decodePass(a, alphabet: lettersFirst, initialOffsets: [48, 46, 13, 30, 49, 3]) else {
                return url
            }
            let outBytes = layout.order.map { b[$0] }
            guard let decoded = String(bytes: outBytes, encoding: .ascii) else { return url }
            cache[input] = decoded
            value = decoded
        }
        // Replace only the n value slice in the query without re-serializing the URL.
        let prefixCount = query.distance(from: query.startIndex, to: fullRange.upperBound) - input.count
        let replaceStart = url.index(queryStart, offsetBy: prefixCount)
        let replaceEnd = url.index(replaceStart, offsetBy: input.count)
        return String(url[..<replaceStart]) + value + String(url[replaceEnd...])
    }

    // MARK: - Media Signature Decoder (Player 6a2b8527, STS 20796)

    static func decodeBase64URL(_ value: String) -> [UInt8]? {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty else { return nil }
        var eqCount = 0
        for b in bytes {
            if b == UInt8(ascii: "=") {
                eqCount += 1
            } else {
                if eqCount > 0 { return nil }
                guard isBase64URLChar(b) else { return nil }
            }
        }
        if eqCount > 2 || (eqCount > 0 && bytes.count % 4 != 0) { return nil }
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count * 3) / 4)
        var pending = 0
        var bits = 0
        for b in bytes {
            if b == UInt8(ascii: "=") { break }
            guard let idx = b64Alphabet.firstIndex(of: b) else { return nil }
            pending = (pending << 6) | idx
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((pending >> bits) & 0xFF))
                pending &= (1 << bits) - 1
            }
        }
        return (pending == 0 && bits != 6) ? out : nil
    }

    private static func isBase64URLChar(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x5F
    }

    private static func isFramedDER(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count % 4 == 0 else { return false }
        let body = bytes.prefix { $0 != UInt8(ascii: "=") }
        let pad = bytes.count - body.count
        guard (95...103).contains(body.count), pad <= 2,
              body.allSatisfy(isBase64URLChar),
              bytes.dropFirst(body.count).allSatisfy({ $0 == UInt8(ascii: "=") }) else {
            return false
        }
        guard let decoded = decodeBase64URL(value),
              decoded.count > 7,
              decoded[5] == 0x30,
              Int(decoded[6]) == decoded.count - 7 else {
            return false
        }
        var at = 7
        for _ in 0..<2 {
            guard at + 2 <= decoded.count else { return false }
            let length = Int(decoded[at + 1])
            guard decoded[at] == 2, length >= 30, length <= 33, at + 2 + length <= decoded.count else { return false }
            at += 2
            if decoded[at] >= 128 || (decoded[at] == 0 ? decoded[at + 1] < 128 : length > 32) {
                return false
            }
            at += length
        }
        return at == decoded.count
    }

    static func mediaSignature(_ wire: String, signatureTimestamp: Int?) -> String? {
        guard signatureTimestamp == supportedSTS else { return nil }
        let bytes = Array(wire.utf8)
        guard [101, 105, 109].contains(bytes.count),
              bytes.allSatisfy({ isBase64URLChar($0) || $0 == UInt8(ascii: "=") }) else {
            return nil
        }
        var chars = bytes
        chars.swapAt(0, 22)
        chars.reverse()
        chars.swapAt(0, 34)
        chars.swapAt(2, 13)
        let sliced = Array(chars[2..<(chars.count - 3)])
        guard let value = String(bytes: sliced, encoding: .ascii), isFramedDER(value) else { return nil }
        return value
    }

    // MARK: - Envelope & Media URL Validation

    struct Envelope {
        var url: String?
        var sig: String?
        var signature: String?
        var sp: String?
        var s: String?
    }

    static func unpackEnvelope(_ raw: String) -> Envelope? {
        guard raw.utf8.count <= 65536 else { return nil }
        var env = Envelope()
        var seen = Set<String>()
        for field in raw.split(separator: "&", omittingEmptySubsequences: false) {
            guard let cut = field.firstIndex(of: "=") else { return nil }
            let name = String(field[..<cut])
            guard ["url", "sig", "signature", "sp", "s"].contains(name), !seen.contains(name) else { return nil }
            seen.insert(name)
            let rawVal = String(field[field.index(after: cut)...]).replacingOccurrences(of: "+", with: " ")
            guard let decoded = rawVal.removingPercentEncoding else { return nil }
            switch name {
            case "url": env.url = decoded
            case "sig": env.sig = decoded
            case "signature": env.signature = decoded
            case "sp": env.sp = decoded
            case "s": env.s = decoded
            default: return nil
            }
        }
        if let sp = env.sp, sp != "sig", sp != "signature" { return nil }
        if env.sig != nil && env.signature != nil { return nil }
        if let s = env.s, s.isEmpty || env.sig != nil || env.signature != nil { return nil }
        return env
    }

    static func isValidMediaURL(_ url: String) -> Bool {
        guard url.utf8.count <= 16384 else { return false }
        guard hasMatch(validMediaURLRegex, in: url) else { return false }
        let afterScheme = url.index(url.startIndex, offsetBy: 8)
        guard let slash = url[afterScheme...].firstIndex(of: "/") else { return false }
        let host = String(url[afterScheme..<slash])
        guard host.count <= 253 else { return false }
        return host.split(separator: ".").allSatisfy { $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") }
    }

    private static let mediaFieldKeys: Set<String> = [
        "id", "itag", "mime", "expire", "source", "clen", "dur", "lmt", "xtags", "lang",
        "drc", "vb", "acont", "audio_track_id", "s", "sig", "signature", "live",
        "sparams", "lsparams", "lsig", "c", "cpn", "cver", "n", "sabr", "ump", "sq", "range", "otf"
    ]
    private static let requiredBoundKeys = ["id", "itag", "mime", "expire"]

    private static func isValidSignature(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 1026 else { return false }
        let bytes = Array(value.utf8)
        var eq = 0
        for b in bytes {
            if b == UInt8(ascii: "=") {
                eq += 1
            } else {
                if eq > 0 { return false }
                let ok = (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
                    || b == 0x5F || b == 0x2E || b == 0x7E || b == 0x2D
                if !ok { return false }
            }
        }
        return eq <= 2
    }

    static func mediaFields(_ url: String) -> [String: String]? {
        guard let qIndex = url.firstIndex(of: "?") else { return nil }
        var fields: [String: String] = [:]
        let query = url[url.index(after: qIndex)...]
        for part in query.split(separator: "&", omittingEmptySubsequences: false) {
            let key: String
            let value: String
            if let cut = part.firstIndex(of: "=") {
                guard let k = String(part[..<cut]).removingPercentEncoding,
                      let v = String(part[part.index(after: cut)...]).removingPercentEncoding else { return nil }
                key = k
                value = v
            } else {
                guard let k = String(part).removingPercentEncoding else { return nil }
                key = k
                value = ""
            }
            guard mediaFieldKeys.contains(key) else { continue }
            if fields[key] != nil { return nil }
            if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
            fields[key] = value
        }
        return fields
    }

    private static func isBoundFile(_ fields: [String: String]) -> Bool {
        guard let sparams = fields["sparams"] else { return false }
        let covered = Set(sparams.split(separator: ",").map(String.init))
        return requiredBoundKeys.allSatisfy { !(fields[$0] ?? "").isEmpty && covered.contains($0) }
    }

    // MARK: - XTags Parser (Plain or Protobuf)

    static func parseXTags(_ raw: Any?) -> [String: String]? {
        var tags: [String: String] = [:]
        guard let raw else { return tags }
        guard let str = raw as? String else { return nil }
        if str.isEmpty { return tags }
        guard str.utf8.count <= 1024, let value = str.removingPercentEncoding else { return nil }
        if hasMatch(xtagsPlainRegex, in: value) {
            for field in value.split(whereSeparator: { $0 == ":" || $0 == "&" }) {
                guard let cut = field.firstIndex(of: "="), cut > field.startIndex else { return nil }
                let name = String(field[..<cut])
                guard ["acont", "lang", "drc", "vb"].contains(name) else { continue }
                let val = String(field[field.index(after: cut)...])
                if tags[name] != nil || val.isEmpty { return nil }
                tags[name] = val
            }
            return tags
        }
        let normalized = value.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        guard let bytes = decodeBase64URL(normalized) else { return nil }
        var at = 0
        func fieldEnd(_ limit: Int) -> Int? {
            guard at < limit else { return nil }
            var length = Int(bytes[at]); at += 1
            if length >= 128 {
                guard at < limit, bytes[at] < 128 else { return nil }
                length = (length & 127) + 128 * Int(bytes[at]); at += 1
            }
            return length <= limit - at ? at + length : nil
        }
        while at < bytes.count {
            guard bytes[at] == 10 else { return nil }
            at += 1
            guard let end = fieldEnd(bytes.count) else { return nil }
            var key: String?
            var text: String?
            while at < end {
                let field = bytes[at]; at += 1
                guard let next = fieldEnd(end) else { return nil }
                let part = String(bytes: bytes[at..<next], encoding: .utf8) ?? ""
                if field == 10 && key == nil { key = part }
                else if field == 18 && text == nil { text = part }
                else { return nil }
                at = next
            }
            if let key, ["acont", "lang", "drc", "vb"].contains(key) {
                guard let text, !text.isEmpty, tags[key] == nil else { return nil }
                tags[key] = text
            }
        }
        return tags
    }

    static func audioTags(for format: [String: Any]) -> [String: String]? {
        guard var tags = parseXTags(format["xtags"]) else { return nil }
        let cipherRaw = (format["signatureCipher"] ?? format["signature_cipher"] ?? format["cipher"]) as? String
        let url = (format["url"] as? String) ?? cipherRaw.flatMap { unpackEnvelope($0)?.url }
        guard let url, url.utf8.count <= 16384, let qIndex = url.firstIndex(of: "?") else { return tags }
        for pair in url[url.index(after: qIndex)...].split(separator: "&") {
            guard let cut = pair.firstIndex(of: "="), cut > pair.startIndex else { continue }
            guard String(pair[..<cut]).removingPercentEncoding == "xtags" else { continue }
            guard let fields = parseXTags(String(pair[pair.index(after: cut)...])) else { return nil }
            for (k, v) in fields {
                if let existing = tags[k], existing != v { return nil }
                tags[k] = v
            }
        }
        return tags
    }

    // MARK: - Stream Extraction & Selection (CoreAudio M4A/AAC Native)

    struct ExtractedStream: Sendable {
        let url: String
        let quality: AudioQuality
        let title: String
        let bitrate: Int?
        let size: Int?
        let durationMS: Int?
        let format: String
        let itag: Int?
        let codec: String
        let isProgressiveMP4: Bool
        let isDRC: Bool
        let isVoiceBoost: Bool
        let isDefaultTrack: Bool
        let isOriginal: Bool
        let isRestricted: Bool
        let restrictionReason: String?
        let addVersion: Bool
        let addNonce: Bool
    }

    struct ExtractionResult: Sendable {
        let streams: [ExtractedStream]
        let playable: [ExtractedStream]
        let failureReason: String?
        let hasHighQualityAAC: Bool
        let needsWebFallback: Bool
        let isLoginRequired: Bool
        let isMembershipRequired: Bool
    }

    private static let protectionKeys: Set<String> = [
        "licenseinfo", "licenseinfos", "licenseurl", "drmfamilies", "drmfamily",
        "drmparams", "drmparameters", "drmtracktype", "drminfo", "fairplaykeyuri",
        "fairplay", "widevine", "playready", "contentprotection", "contentprotectionids"
    ]

    private static func hasNonEmptyValue(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed != "0" && trimmed.lowercased() != "false"
        }
        if let arr = value as? [Any] { return !arr.isEmpty }
        if let dict = value as? [String: Any] { return !dict.isEmpty }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue }
            return num.doubleValue != 0
        }
        return false
    }

    private static func isLicensed(_ dict: [String: Any]) -> Bool {
        dict.contains { key, value in
            let norm = key.replacingOccurrences(of: "_", with: "").lowercased()
            return protectionKeys.contains(norm) && hasNonEmptyValue(value)
        }
    }

    private static func metric(_ value: Any?) -> Int? {
        if let n = value as? Int { return n > 0 ? n : nil }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let v = n.intValue
            return v > 0 ? v : nil
        }
        if let s = value as? String, s.count <= 16, s.allSatisfy(\.isNumber), let v = Int(s), v > 0 {
            return v
        }
        return nil
    }

    private static func knownContainer(itag: Int?) -> String? {
        guard let itag else { return nil }
        if [139, 140, 141, 599].contains(itag) { return "audio/mp4" }
        if [249, 250, 251, 600].contains(itag) { return "audio/webm" }
        if [18, 22, 37, 38].contains(itag) { return "video/mp4" }
        return nil
    }

    private static func normalizedContainer(_ mime: String) -> String {
        mime == "audio/x-m4a" || mime == "audio/m4a" ? "audio/mp4" : mime
    }

    private static func detectCodec(_ f: [String: Any], muxed: Bool, inspect: Bool) -> String? {
        let rawMime = ((f["mimeType"] ?? f["mime_type"]) as? String ?? "").lowercased()
        let parts = rawMime.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let type = normalizedContainer(parts.first ?? "")
        let codecParams = parts.dropFirst().filter { $0.hasPrefix("codecs") }
        guard codecParams.count <= 1 else { return nil }

        var declared = ""
        if let param = codecParams.first, let eq = param.firstIndex(of: "=") {
            declared = String(param[param.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                .replacingOccurrences(of: " ", with: "")
        }
        let extra = (f["codecs"] as? String ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        if !codecParams.isEmpty && (declared.isEmpty || (!extra.isEmpty && extra != declared)) { return nil }
        let names = (declared.isEmpty ? extra : declared).split(separator: ",").map(String.init)

        func isAAC(_ s: String) -> Bool { hasMatch(aacCodecRegex, in: s) }
        func isVideo(_ s: String) -> Bool { hasMatch(videoCodecRegex, in: s) }

        if muxed {
            if type == "video/mp4" && names.count == 2 && names.contains(where: isVideo) && names.contains(where: isAAC) {
                return "AAC"
            }
            return nil
        }
        if metric(f["width"]) != nil || metric(f["height"]) != nil || (f["qualityLabel"] as? String)?.isEmpty == false {
            return nil
        }
        if !declared.isEmpty || !extra.isEmpty {
            guard names.count == 1 else { return nil }
            if (type == "audio/mp4" || inspect) && isAAC(names[0]) { return "AAC" }
            if type == "audio/webm" && names[0] == "opus" { return "Opus" }
            return nil
        }
        let known = knownContainer(itag: metric(f["itag"]))
        if type == "application/mp4" && known == "audio/mp4" { return "AAC" }
        guard type == known else { return nil }
        if type == "audio/mp4" { return "AAC" }
        if type == "audio/webm" { return "Opus" }
        return nil
    }

    private static func audioTier(format f: [String: Any], bitrate: Int?) -> AudioQuality? {
        if let q = f["audioQuality"] as? String {
            switch q {
            case "AUDIO_QUALITY_HIGH": return .exhigh
            case "AUDIO_QUALITY_MEDIUM": return .higher
            case "AUDIO_QUALITY_LOW": return .standard
            default: break
            }
        }
        if let itag = metric(f["itag"]) {
            if itag == 141 { return .exhigh }
            if itag == 140 { return .higher }
            if itag == 139 || itag == 599 { return .standard }
        }
        if let bitrate {
            if bitrate >= 200_000 { return .exhigh }
            if bitrate >= 96_000 { return .higher }
            return .standard
        }
        return nil
    }

    static func isLive(_ data: [String: Any]) -> Bool {
        let video = data["videoDetails"] as? [String: Any]
        let micro = (data["microformat"] as? [String: Any])?["playerMicroformatRenderer"] as? [String: Any]
        let broadcast = micro?["liveBroadcastDetails"] as? [String: Any]
        if (video?["isLive"] as? Bool) == true || (video?["isLiveNow"] as? Bool) == true
            || (video?["isUpcoming"] as? Bool) == true
            || (video?["musicVideoType"] as? String) == "MUSIC_VIDEO_TYPE_LIVE"
            || (broadcast?["isLiveNow"] as? Bool) == true {
            return true
        }
        let status = data["playabilityStatus"] as? [String: Any]
        let liveFlag = (video?["isLiveContent"] as? Bool) == true || status?["liveStreamability"] != nil
        return liveFlag && metric(video?["lengthSeconds"]) == nil && broadcast?["endTimestamp"] == nil
    }

    static func audioOnlyGrant(_ status: [String: Any]?) -> Bool? {
        guard let status else { return nil }
        let wrapper = status["audioOnlyPlayability"] as? [String: Any]
        let renderer = wrapper?["audioOnlyPlayabilityRenderer"] as? [String: Any]
        let grants = [
            renderer?["audioOnlyAvailability"],
            wrapper?["audioOnlyAvailability"],
            status["audioOnlyAvailability"]
        ].compactMap { $0 }
        if grants.isEmpty { return wrapper == nil ? nil : false }
        return grants.allSatisfy { ($0 as? String) == "FEATURE_AVAILABILITY_ALLOWED" }
    }

    private static func hasAdConflict(_ data: [String: Any], videoID: String) -> Bool {
        let video = data["videoDetails"] as? [String: Any]
        let media = data["streamingData"] as? [String: Any]
        if (video?["isAd"] as? Bool) == true || (media?["isAd"] as? Bool) == true { return true }
        let slots = YouTubeMusicParser.rows(data["adSlots"])
        for slot in slots {
            let s = slot["adSlotRenderer"] as? [String: Any]
            let layout = ((s?["fulfillmentContent"] as? [String: Any])?["fulfilledLayout"] ?? s?["fulfilledLayout"]) as? [String: Any]
            let bytes = layout?["playerBytesAdLayoutRenderer"] as? [String: Any]
            let clip = ((bytes?["renderingContent"] as? [String: Any])?["instreamVideoAdRenderer"] ?? bytes?["instreamVideoAdRenderer"]) as? [String: Any]
            if (clip?["externalVideoId"] as? String) == videoID { return true }
        }
        return false
    }

    static func classifyRefusal(_ status: [String: Any]) -> (reason: String, isLogin: Bool, isMembership: Bool) {
        let statusName = YouTubeMusicParser.str(status["status"])
        let errorMsg = (status["errorScreen"] as? [String: Any])?["playerErrorMessageRenderer"] as? [String: Any]
        let primary = YouTubeMusicParser.str(status["reason"]).isEmpty ? YouTubeMusicParser.label(errorMsg?["reason"]) : YouTubeMusicParser.str(status["reason"])
        let secondary = YouTubeMusicParser.label(errorMsg?["subreason"])
        let combined = [YouTubeMusicParser.str(status["reason"]), YouTubeMusicParser.label(errorMsg?["reason"]), secondary]
            .filter { !$0.isEmpty }.joined(separator: " ")

        if statusName == "AGE_CHECK_REQUIRED" || statusName == "CONTENT_CHECK_REQUIRED"
            || hasMatch(ageBotRegex, in: combined) {
            return (providerLocalized("需要年龄或人机验证，暂时无法直接播放", "Age or bot verification required"), false, false)
        }
        if statusName == "LOGIN_REQUIRED" {
            return (providerLocalized("需要登录 YouTube Music 账号后播放", "Sign in to YouTube Music to play this track"), true, false)
        }
        if hasMatch(regionRegex, in: combined) {
            return (providerLocalized("该曲目在当前地区不可用", "This track is not available in your region"), false, false)
        }
        if hasMatch(notFoundRegex, in: combined) {
            return (providerLocalized("曲目已下架或不存在", "Track not found or removed"), false, false)
        }
        let noMembership = hasMatch(noMembershipRegex, in: combined)
        let membership = hasMatch(premiumExactRegex, in: primary.isEmpty ? secondary : primary)
            || hasMatch(premiumOnlyRegex, in: combined)
            || hasMatch(premiumKeywordRegex, in: combined)
            || hasMatch(premiumZHRegex, in: combined)
        if membership && !noMembership {
            return (providerLocalized("需要 YouTube Music Premium 会员", "YouTube Music Premium required"), false, true)
        }
        if hasMatch(signInRegex, in: combined) {
            return (providerLocalized("需要登录 YouTube Music 账号", "Sign in required"), true, false)
        }
        let fallback = primary.isEmpty ? providerLocalized("该曲目暂无法播放", "This track is currently unplayable") : primary
        return (fallback, false, false)
    }

    private struct ResolvedAddress {
        let url: String
        let itag: Int?
        let size: Int?
        let durationMS: Int?
        let addVersion: Bool
        let addNonce: Bool
    }

    private static func validateURL(_ url: String, format f: [String: Any], media: [String: Any],
                                    signatureTimestamp: Int?, nCache: inout [String: String]) -> ResolvedAddress? {
        guard isValidMediaURL(url) else { return nil }
        if url == (media["serverAbrStreamingUrl"] as? String)
            || url == (media["hlsManifestUrl"] as? String)
            || url == (media["dashManifestUrl"] as? String) {
            return nil
        }
        guard let fields = mediaFields(url) else { return nil }
        if fields["s"] != nil { return nil }
        if fields["sig"] != nil && fields["signature"] != nil { return nil }
        let signature = fields["sig"] ?? fields["signature"]
        if let signature, !isValidSignature(signature) { return nil }
        let nowMS = Int(Date().timeIntervalSince1970 * 1000)
        if let exp = fields["expire"] {
            guard exp.count <= 12, exp.allSatisfy(\.isNumber), let expSec = Int(exp), expSec * 1000 > nowMS + 60_000 else {
                return nil
            }
        }
        if fields["live"] == "1" || fields["source"] == "yt_live_broadcast" { return nil }
        if fields["sabr"] == "1" || fields["ump"] == "1" { return nil }
        if fields["sq"] != nil || fields["range"] != nil || fields["otf"] == "1" { return nil }

        let itag = metric(fields["itag"])
        let declared = metric(f["itag"])
        if let declared, let itag, declared != itag { return nil }
        let size = metric(fields["clen"]) ?? metric(f["contentLength"])
        let bound = isBoundFile(fields) && (itag ?? declared) != nil && fields["expire"] != nil
        let covered = Set((fields["sparams"] ?? "").split(separator: ",").map(String.init))
        let local = Set((fields["lsparams"] ?? "").split(separator: ",").map(String.init))
        func isProtected(_ key: String) -> Bool { covered.contains(key) || local.contains(key) }

        var finalURL = url
        if fields["n"] != nil && !isProtected("n") && signatureTimestamp == supportedSTS {
            finalURL = normalizeMediaN(url, cache: &nCache)
        }
        var durationMS: Int? = metric(f["approxDurationMs"])
        if durationMS == nil, let durStr = fields["dur"], let durSec = Double(durStr), durSec > 0 {
            durationMS = Int((durSec * 1000).rounded())
        }
        let isWebRemix = fields["c"] == "WEB_REMIX" && signature != nil && bound
        let addVersion = isWebRemix && fields["cver"] == nil && !isProtected("cver")
        let addNonce = isWebRemix && fields["cpn"] == nil && !isProtected("cpn")
        return ResolvedAddress(url: finalURL, itag: itag ?? declared, size: size, durationMS: durationMS,
                               addVersion: addVersion, addNonce: addNonce)
    }

    private static func resolveFormatURL(_ f: [String: Any], media: [String: Any],
                                         signatureTimestamp: Int?, nCache: inout [String: String]) -> ResolvedAddress? {
        if let direct = f["url"] as? String, !direct.isEmpty,
           let resolved = validateURL(direct, format: f, media: media, signatureTimestamp: signatureTimestamp, nCache: &nCache) {
            return resolved
        }
        let cipherRaw = (f["signatureCipher"] ?? f["signature_cipher"] ?? f["cipher"]) as? String
        guard let cipherRaw, !cipherRaw.isEmpty, let env = unpackEnvelope(cipherRaw) else { return nil }
        guard let base = env.url ?? (f["url"] as? String), !base.isEmpty, isValidMediaURL(base) else { return nil }
        let sp = env.sp ?? "signature"
        if let s = env.s {
            guard let decodedSig = mediaSignature(s, signatureTimestamp: signatureTimestamp) else { return nil }
            let encoded = NativePlatformHTTP.percentEncode(decodedSig)
            return validateURL("\(base)&\(sp)=\(encoded)", format: f, media: media, signatureTimestamp: signatureTimestamp, nCache: &nCache)
        }
        if let sig = env.sig ?? env.signature, isValidSignature(sig) {
            let encoded = NativePlatformHTTP.percentEncode(sig)
            return validateURL("\(base)&\(sp)=\(encoded)", format: f, media: media, signatureTimestamp: signatureTimestamp, nCache: &nCache)
        }
        return validateURL(base, format: f, media: media, signatureTimestamp: signatureTimestamp, nCache: &nCache)
    }

    static func extractStreams(from data: [String: Any], videoID: String, signatureTimestamp: Int?,
                               isPremium: Bool, isSignedIn: Bool) -> ExtractionResult {
        let status = data["playabilityStatus"] as? [String: Any]
        let statusStr = YouTubeMusicParser.str(status?["status"])
        if statusStr != "OK" {
            let refusal = classifyRefusal(status ?? [:])
            return ExtractionResult(streams: [], playable: [], failureReason: refusal.reason,
                                    hasHighQualityAAC: false, needsWebFallback: false,
                                    isLoginRequired: refusal.isLogin, isMembershipRequired: refusal.isMembership)
        }
        let videoDetails = data["videoDetails"] as? [String: Any]
        if let returnedID = videoDetails?["videoId"] as? String, !returnedID.isEmpty, returnedID != videoID {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("返回的曲目信息不匹配", "Mismatched video ID"),
                                    hasHighQualityAAC: false, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: false)
        }
        if hasAdConflict(data, videoID: videoID) {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("跳过广告流", "Ad stream skipped"),
                                    hasHighQualityAAC: false, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: false)
        }
        if audioOnlyGrant(status) == false {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("该内容不支持纯音频播放", "Audio-only playback not allowed"),
                                    hasHighQualityAAC: false, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: false)
        }
        if isLive(data) {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("暂不支持直播流播放", "Live streams are not supported"),
                                    hasHighQualityAAC: false, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: false)
        }
        guard let media = data["streamingData"] as? [String: Any] else {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("未获取到可播放的音频流", "No streaming data available"),
                                    hasHighQualityAAC: false, needsWebFallback: true, isLoginRequired: false, isMembershipRequired: false)
        }
        if isLicensed(media) {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("受 DRM 保护的曲目暂无法直接播放", "DRM-protected content cannot be played"),
                                    hasHighQualityAAC: false, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: false)
        }
        let adaptive = YouTubeMusicParser.rows(media["adaptiveFormats"] ?? media["adaptive_formats"])
        let regular = YouTubeMusicParser.rows(media["formats"])

        // Compute Premium signal BEFORE checking `requiresPremium` / `isPremiumOnly`
        // so cold-start `session.premium == nil` never falsely rejects real Premium users.
        let hasHighQualityAAC = isSignedIn && adaptive.contains { f in
            let itag = metric(f["itag"])
            let quality = f["audioQuality"] as? String
            return (itag == 141 || quality == "AUDIO_QUALITY_HIGH") && !isLicensed(f)
        }

        let effectivePremium = isPremium || hasHighQualityAAC
        if !effectivePremium && ((media["requiresPremium"] as? Bool) == true || (media["isPremiumOnly"] as? Bool) == true) {
            return ExtractionResult(streams: [], playable: [], failureReason: providerLocalized("需要 YouTube Music Premium 会员", "YouTube Music Premium required"),
                                    hasHighQualityAAC: hasHighQualityAAC, needsWebFallback: false, isLoginRequired: false, isMembershipRequired: true)
        }
        let musicVideoType = videoDetails?["musicVideoType"] as? String
        let isPublicVideo = musicVideoType == "MUSIC_VIDEO_TYPE_UGC" || musicVideoType == "MUSIC_VIDEO_TYPE_OMV"
        let allowAudioOnly = audioOnlyGrant(status) != false
        let videoSeconds = metric(videoDetails?["lengthSeconds"])

        struct RawCandidate {
            let raw: [String: Any]
            let codec: String
            let isMuxed: Bool
            let isInspect: Bool
            let itag: Int?
            let trackID: String
            let language: String?
            let variant: String
            let isOriginal: Bool
            let isDefault: Bool
            let isDRC: Bool
            let isVB: Bool
            let isAlternate: Bool
        }

        var audioCandidates: [RawCandidate] = []
        var mp4Candidates: [RawCandidate] = []
        let allFormats = adaptive.map { ($0, true) } + regular.map { ($0, false) }

        for (raw, isAdaptive) in allFormats {
            if (raw["isAd"] as? Bool) == true || (raw["isAdFormat"] as? Bool) == true { continue }
            if isLicensed(raw) { continue }
            if let fType = raw["type"] as? String,
               ["FORMAT_STREAM_TYPE_OTF", "FORMAT_STREAM_TYPE_HLS", "FORMAT_STREAM_TYPE_DASH", "FORMAT_STREAM_TYPE_SABR"].contains(fType) {
                continue
            }
            var f = raw
            let rawMime = ((f["mimeType"] ?? f["mime_type"]) as? String) ?? knownContainer(itag: metric(f["itag"])) ?? ""
            if f["mimeType"] == nil { f["mimeType"] = rawMime }
            let baseType = normalizedContainer(rawMime.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
            if baseType.hasSuffix("mpegurl") || baseType.hasSuffix("dash+xml") { continue }

            let isAudio = baseType.hasPrefix("audio/")
            let isMP4Fallback = !isAudio && (baseType == "application/mp4" || (!isAdaptive && baseType == "video/mp4"))
            guard isAudio || isMP4Fallback else { continue }

            let muxed = isMP4Fallback && baseType == "video/mp4"
            let inspect = isMP4Fallback
            guard let codec = detectCodec(f, muxed: muxed, inspect: inspect) else { continue }
            // Skip Opus/WebM on macOS & iOS: CoreAudio plays AAC/M4A natively.
            if codec != "AAC" { continue }

            let tags = audioTags(for: f)
            let track = f["audioTrack"] as? [String: Any]
            let original = tags?["acont"] == "original"
            let variant = tags?["acont"] ?? "original"
            let defaultTrack = (track?["audioIsDefault"] as? Bool) == true || (track?["audioIsDefault"] as? String) == "true"
            let notDefault = (track?["audioIsDefault"] as? Bool) == false || (track?["audioIsDefault"] as? String) == "false"
            let drc = (f["isDrc"] as? Bool) == true || (tags?["drc"] != nil && tags?["drc"] != "0")
            let vb = (f["isVb"] as? Bool) == true || (tags?["vb"] != nil && tags?["vb"] != "0")
            let alternate = tags == nil || variant != "original" || (!original && notDefault)

            let candidate = RawCandidate(
                raw: f, codec: codec, isMuxed: muxed, isInspect: inspect,
                itag: metric(f["itag"]), trackID: (track?["id"] as? String) ?? "",
                language: tags?["lang"], variant: variant, isOriginal: original,
                isDefault: defaultTrack, isDRC: drc, isVB: vb, isAlternate: alternate
            )
            if isAudio { audioCandidates.append(candidate) }
            else if allowAudioOnly { mp4Candidates.append(candidate) }
        }

        let mainPool = audioCandidates.isEmpty ? mp4Candidates : audioCandidates
        let selectable = mainPool.filter { !$0.isAlternate }
        let primary = selectable.first(where: { $0.isOriginal && $0.isDefault })
            ?? selectable.first(where: { $0.isOriginal })
            ?? selectable.first(where: { $0.isDefault })
            ?? selectable.first
            ?? mainPool.first

        func matchesPrimary(_ c: RawCandidate) -> Bool {
            guard let primary else { return true }
            if c.isAlternate && !primary.isAlternate { return false }
            return c.trackID == primary.trackID && c.language == primary.language && c.variant == primary.variant
        }

        var nCache: [String: String] = [:]
        var extracted: [ExtractedStream] = []

        for c in (audioCandidates + mp4Candidates) {
            guard matchesPrimary(c) else { continue }
            let requiresPrem = (c.raw["requiresPremium"] as? Bool) == true || (c.raw["isPremiumOnly"] as? Bool) == true
            let addr = resolveFormatURL(c.raw, media: media, signatureTimestamp: signatureTimestamp, nCache: &nCache)
            let size = metric(c.raw["contentLength"]) ?? addr?.size
            let durationMS = metric(c.raw["approxDurationMs"]) ?? addr?.durationMS
            if let videoSeconds, let durationMS, abs(durationMS - videoSeconds * 1000) > 2500 { continue }

            let audioRate = metric(c.raw["audioBitrate"])
            let fileRate = metric(c.raw["averageBitrate"]) ?? metric(c.raw["bitrate"])
            let validAudioRate = audioRate.flatMap { ($0 >= 8000 && $0 <= 1_024_000 && (fileRate == nil || $0 < fileRate!)) ? $0 : nil }
            let reportedRate = c.isInspect ? validAudioRate : (fileRate ?? validAudioRate)
            let estimatedRate: Int? = (!c.isInspect && reportedRate == nil && size != nil && durationMS != nil && durationMS! > 0)
                ? Int((Double(size!) * 8000.0 / Double(durationMS!)).rounded())
                : nil
            let bitrate = reportedRate ?? estimatedRate
            guard let tier = audioTier(format: c.raw, bitrate: bitrate) else { continue }

            let kbpsText = bitrate.map { "\(reportedRate == nil ? " ≈" : " ")\(Int((Double($0) / 1000.0).rounded())) kbps" } ?? ""
            let title = "\(c.isInspect ? "AAC (MP4)" : "AAC")\(kbpsText)"

            let blockedReason: String?
            if !effectivePremium && requiresPrem {
                blockedReason = providerLocalized("需要 YouTube Music Premium 会员", "YouTube Music Premium required")
            } else if addr == nil {
                blockedReason = providerLocalized("当前流地址不可用", "Stream URL unavailable")
            } else {
                blockedReason = nil
            }

            extracted.append(ExtractedStream(
                url: addr?.url ?? "",
                quality: tier,
                title: title,
                bitrate: bitrate,
                size: size,
                durationMS: durationMS,
                format: c.isInspect ? "mp4" : "m4a",
                itag: c.itag ?? addr?.itag,
                codec: c.codec,
                isProgressiveMP4: c.isInspect,
                isDRC: c.isDRC,
                isVoiceBoost: c.isVB,
                isDefaultTrack: c.isDefault,
                isOriginal: c.isOriginal,
                isRestricted: blockedReason != nil,
                restrictionReason: blockedReason,
                addVersion: addr?.addVersion ?? false,
                addNonce: addr?.addNonce ?? false
            ))
        }

        // Rank: playable first, standalone M4A over progressive MP4, default/original, clean (non-DRC/VB), higher bitrate.
        extracted.sort { a, b in
            if a.isRestricted != b.isRestricted { return !a.isRestricted }
            if a.isProgressiveMP4 != b.isProgressiveMP4 { return !a.isProgressiveMP4 }
            if a.isDefaultTrack != b.isDefaultTrack { return a.isDefaultTrack }
            if a.isDRC != b.isDRC { return !a.isDRC }
            if a.isVoiceBoost != b.isVoiceBoost { return !a.isVoiceBoost }
            return (a.bitrate ?? 0) > (b.bitrate ?? 0)
        }

        let hasStandalone = extracted.contains { !$0.isProgressiveMP4 && !$0.isRestricted }
        let offered = hasStandalone ? extracted.filter { !$0.isProgressiveMP4 } : extracted
        let playable = offered.filter { !$0.isRestricted && !$0.url.isEmpty }
        let needsWeb = playable.isEmpty && isPublicVideo
        let reason: String? = playable.isEmpty
            ? (offered.first?.restrictionReason ?? providerLocalized("未找到可播放的 AAC 音频流", "No playable AAC audio stream found"))
            : nil

        return ExtractionResult(
            streams: offered,
            playable: playable,
            failureReason: reason,
            hasHighQualityAAC: hasHighQualityAAC,
            needsWebFallback: needsWeb,
            isLoginRequired: false,
            isMembershipRequired: false
        )
    }
}
