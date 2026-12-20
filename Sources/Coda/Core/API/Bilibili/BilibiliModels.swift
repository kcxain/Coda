import Foundation

// MARK: - Constants & Keys

enum BilibiliConstants {
    static let siteURL = "https://www.bilibili.com/"
    static let originURL = "https://www.bilibili.com"
    static let searchReferer = "https://search.bilibili.com/"
    static let searchOrigin = "https://search.bilibili.com"
    static let apiBase = "https://api.bilibili.com/x/"
    static let passportBase = "https://passport.bilibili.com/x/passport-login/"
    static let qrBase = passportBase + "web/qrcode/"
    static let suggestURL = "https://s.search.bilibili.com/main/suggest"
    static let grpcPlayViewUnite = "https://grpc.biliapi.net/bilibili.app.playerunite.v1.Player/PlayViewUnite"

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36"
    static let nativePlayerUserAgent = "Coda/1 CFNetwork Darwin"

    static let credentialKeys = [
        "SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "buvid3", "buvid4"
    ]

    /// Exact Bilibili TV glyph path on a 24-point grid (from CodaPlugins/bilibili/plugin.json).
    static let glyph = "5.7 5.25 m 7 5.25 l 5.15 3.4 l 4.68 2.93 4.68 2.17 5.15 1.7 c 5.62 1.23 6.38 1.23 6.85 1.7 c 10.4 5.25 l 13.6 5.25 l 17.15 1.7 l 17.62 1.23 18.38 1.23 18.85 1.7 c 19.32 2.17 19.32 2.93 18.85 3.4 c 17 5.25 l 18.3 5.25 l 20.9 5.25 23 7.35 23 9.95 c 23 17.05 l 23 19.65 20.9 21.75 18.3 21.75 c 5.7 21.75 l 3.1 21.75 1 19.65 1 17.05 c 1 9.95 l 1 7.35 3.1 5.25 5.7 5.25 c h 5.7 7.65 m 4.43 7.65 3.4 8.68 3.4 9.95 c 3.4 17.05 l 3.4 18.32 4.43 19.35 5.7 19.35 c 18.3 19.35 l 19.57 19.35 20.6 18.32 20.6 17.05 c 20.6 9.95 l 20.6 8.68 19.57 7.65 18.3 7.65 c h 8.25 10.6 m 8.97 10.6 9.55 11.18 9.55 11.9 c 9.55 15.1 l 9.55 15.82 8.97 16.4 8.25 16.4 c 7.53 16.4 6.95 15.82 6.95 15.1 c 6.95 11.9 l 6.95 11.18 7.53 10.6 8.25 10.6 c h 15.75 10.6 m 16.47 10.6 17.05 11.18 17.05 11.9 c 17.05 15.1 l 17.05 15.82 16.47 16.4 15.75 16.4 c 15.03 16.4 14.45 15.82 14.45 15.1 c 14.45 11.9 l 14.45 11.18 15.03 10.6 15.75 10.6 c h"

    /// PluginData metadata keys compatible with persisted platform-catalog.json.
    static let artistsKey = "_artists"
    static let albumKey = "_album"
    static let likedKey = "_liked"
    static let kindKey = "_kind"
    static let playCountKey = "_playCount"
    static let copywriterKey = "_copywriter"
    static let creatorNameKey = "_creatorName"
    static let creatorAvatarKey = "_creatorAvatar"
    static let descriptionKey = "_description"

    static let musicTIDs: Set<Int> = [28, 29, 30, 31, 59, 130, 193, 243, 244, 265, 266, 267]
}

// MARK: - Errors

enum BilibiliError: LocalizedError, Sendable {
    case authRequired(String)
    case riskControl(String)
    case rateLimited(String)
    case notFound(String)
    case noStream(String)
    case regionBlocked(String)
    case invalidResponse(String)
    case network(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .authRequired(let msg),
             .riskControl(let msg),
             .rateLimited(let msg),
             .notFound(let msg),
             .noStream(let msg),
             .regionBlocked(let msg),
             .invalidResponse(let msg),
             .network(let msg),
             .unsupported(let msg):
            return msg
        }
    }

    var isNotFound: Bool {
        if case .notFound = self { return true }
        return false
    }

    var isAuthRequired: Bool {
        if case .authRequired = self { return true }
        return false
    }
}

// MARK: - Audio Stream Models

struct BilibiliAudioStream: Sendable, Hashable {
    enum Codec: String, Sendable {
        case aac = "AAC"
        case flac = "FLAC"
        case dolby = "Dolby"
    }

    let id: Int
    let codec: Codec
    let urls: [String]
    let bitrate: Int
    let quality: AudioQuality
    let actual: AudioQuality
    let durationMS: Int
    var expectedSize: Int? = nil

    var formatExtension: String {
        switch codec {
        case .aac: return "m4a"
        case .flac: return "flac"
        case .dolby: return "m4a"
        }
    }

    var displayTitle: String {
        let kbps = bitrate > 0 ? " · \(Int((Double(bitrate) / 1000.0).rounded())) kbps" : ""
        return "\(codec.rawValue)\(kbps)"
    }
}

struct BilibiliResolvedAudio: Sendable {
    let url: String
    let durationMS: Int
    let bitrate: Int
    let size: Int
    let format: String
    let quality: AudioQuality
}

// MARK: - Validators & Sanitizers

enum BilibiliValidators {
    static func safeCookie(_ value: String?) -> Bool {
        guard let value, !value.isEmpty, value.count <= 2048 else { return false }
        for scalar in value.unicodeScalars {
            if scalar.value < 0x21 || scalar.value > 0x7E { return false }
            if scalar == ";" || scalar == "," || scalar == "\\" || scalar == "\"" { return false }
        }
        return true
    }

    static func bv(_ value: String?) -> String? {
        guard let value, value.count == 12, value.hasPrefix("BV") else { return nil }
        let rest = value.dropFirst(2)
        guard rest.unicodeScalars.allSatisfy({
            ("0"..."9").contains($0) || ("a"..."z").contains($0) || ("A"..."Z").contains($0)
        }) else { return nil }
        return value
    }

    static func numberID(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.count <= 18, value.first != "0" else { return nil }
        guard value.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return value
    }

    static func numberID(_ value: JSONValue?) -> String? {
        numberID(value?.string)
    }

    static func hex32(_ value: String?) -> Bool {
        guard let value, value.count == 32 else { return false }
        return value.unicodeScalars.allSatisfy {
            ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0)
        }
    }

    static func cleanText(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var s = raw.replacingOccurrences(of: #"</?em\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")
        ]
        for (entity, replacement) in entities {
            s = s.replacingOccurrences(of: entity, with: replacement)
        }
        s = s.replacingOccurrences(of: #"[\x00-\x1f]+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanText(_ value: JSONValue?) -> String {
        cleanText(value?.string)
    }

    static func normalizeImageURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        var address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("//") {
            address = "https:" + address
        } else if address.hasPrefix("http://") {
            address = "https://" + address.dropFirst(7)
        }
        guard let url = URL(string: address),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host.hasSuffix(".hdslb.com") || host.hasSuffix(".biliimg.com") || host.hasSuffix(".bilibili.com")
                || host == "hdslb.com" || host == "biliimg.com" || host == "bilibili.com"
        else { return nil }
        return url
    }

    static func normalizeImageURL(_ value: JSONValue?) -> URL? {
        normalizeImageURL(value?.string)
    }

    static func validMediaURL(_ raw: String?) -> Bool {
        guard let raw, !raw.isEmpty, raw.count <= 16384,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".bilivideo.com")
            || host.hasSuffix(".bilivideo.cn")
            || host.hasSuffix(".bilivideo.net")
            || (host.hasPrefix("upos-") && host.hasSuffix(".akamaized.net"))
    }

    static func validSubtitleURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        var address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("//") {
            address = "https:" + address
        } else if address.hasPrefix("http://") {
            address = "https://" + address.dropFirst(7)
        }
        guard let url = URL(string: address),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              (host.hasSuffix(".hdslb.com") || host.hasSuffix(".biliimg.com")),
              url.path.hasPrefix("/bfs/") else { return nil }
        return url
    }

    static func parseDurationSeconds(_ value: JSONValue?) -> Double {
        if let num = value?.double, num.isFinite, num > 0 { return num }
        guard let text = value?.string, !text.isEmpty else { return 0 }
        if let num = Double(text), num.isFinite, num > 0 { return num }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

// MARK: - Title & Credit Parser (Port of metadata.ts)

enum BilibiliTitleParser {
    struct CreditResult {
        let name: String
        let singer: String
        let tags: [String]
        let anthology: Bool
    }

    private static let versionRules: [(pattern: String, label: String)] = [
        (#"翻唱|翻[弹彈奏]|翻自|\bcover\b|AI(?:翻|歌手|声线)"#, "翻唱"),
        (#"现场|現場|演唱[会會]|音[乐樂][会會]|ライブ|\blive\b(?!\s+[a-z])|\blive\s+(?:at|in|from|ver)\b"#, "现场"),
        (#"混音版|混音重制|\b(?:remix|rmx)\b"#, "Remix"),
        (#"\bdj\b|慢[摇搖]"#, "DJ"),
        (#"加速|倍速|sped\s*up|nightcore"#, "加速版"),
        (#"降速|[减減]速|慢速|slowed"#, "慢速版"),
        (#"伴奏|纯音乐|純音樂|instrumental|off\s*vocal|\b(?:inst|karaoke)\b|オフボーカル"#, "伴奏"),
        (#"[钢鋼]琴版|piano ver"#, "钢琴版"),
        (#"吉他版|guitar ver"#, "吉他版"),
        (#"不插[电電]|acoustic|unplugged"#, "不插电"),
        (#"交[响響]版|orchestral? ver"#, "交响版"),
        (#"女[声聲生]版"#, "女声版"),
        (#"男[声聲生]版"#, "男声版"),
        (#"(?:合|对|對)唱版|\bduet\b"#, "合唱版"),
        (#"[粤粵][语語]版"#, "粤语版"),
        (#"(?:[国國][语語]|普通[话話])版"#, "国语版"),
        (#"日[文语語]版|japanese ver"#, "日语版"),
        (#"英[文语語]版|english ver"#, "英文版"),
        (#"[韩韓][文语語]版|korean ver"#, "韩语版"),
        (#"\bdemo\b|小[样樣]"#, "Demo"),
        (#"加[长長]版|\bextended\b"#, "加长版"),
        (#"剪[辑輯]版|radio edit"#, "剪辑版"),
        (#"片段|short ver|tv\s*(?:size|版)"#, "片段"),
        (#"串[烧燒]|歌[单單]|合集|[连連]播|首精[选選]|\d+\s*首|medley"#, "合集"),
        (#"\bMV\b|音乐录影带"#, "MV")
    ]

    private static let noisePattern = #"官方|高清|超清|无损|音质|纯享|修复|重制|重置|动态|歌[词詞]|字幕|珍藏|Hi[- ]?Res|\b[248]K\b|\d{3,4}p|\b(?:MV|HD|UHD|FLAC|lyrics?|visualizer|official|remastered)\b"#
    private static let promotionPattern = #"的(?:歌|经|成|新|神|一|翻)|推荐|好听|精选|经典|首发|最爱|终于|神曲|歌曲|版本|收录|发行|一响|分享|听完|闭眼|来听|播放|循环|\d+年|入耳|治愈|一首|一曲|完整版|原版|前奏|高能|热歌"#
    private static let nonVocalPattern = #"原唱|翻唱|演唱|主题曲|片[头尾]曲|插曲|原声|群星|华语|欧美|^UP主|作词|作曲|编曲|填词|混音|出品|投稿|背景音乐|^BGM$|^歌手$"#
    private static let categoryPattern = #"古风|国风|流行|民谣|摇滚|纯音|怀旧|金曲|高音|搬运|自制|音频|单曲|试听|音乐|双语|中字|翻制|剪辑|翻译|动态|翻录|^(?:OST|BGM|OP|ED|MAD|AMV|PV|P\d+|BV\w+|[A-Z]{1,3}区)$"#
    private static let commentaryPattern = #"reaction|翻唱挑战赛|乐评|教学|教程|解析|解说|教你|扒谱|乐理|赏析|看完|盘点"#
    private static let collectionPattern = #"[《「][^》」]+[》」]\s*[+×、&和与]\s*[《「]|《[^》]+[+×][^》]+》|混剪|串联|一小时|小时循环"#

    private static func matches(_ pattern: String, in text: String, caseInsensitive: Bool = true) -> Bool {
        let options: NSString.CompareOptions = caseInsensitive ? [.regularExpression, .caseInsensitive] : [.regularExpression]
        return text.range(of: pattern, options: options) != nil
    }

    private static func firstCapture(_ pattern: String, in text: String, group: Int = 1, caseInsensitive: Bool = true) -> String? {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive, .anchorsMatchLines] : [.anchorsMatchLines]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              group < match.numberOfRanges else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    private static func isVariant(_ text: String) -> Bool {
        versionRules.contains { matches($0.pattern, in: text) }
    }

    static func creditKey(name: String, singer: String) -> String {
        "\(name)\t\(singer)".lowercased()
            .replacingOccurrences(of: #"[ \u{3000}]+"#, with: " ", options: .regularExpression)
    }

    static func performers(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let split1 = text.replacingOccurrences(
            of: #"[、，＆]|\s+(?:[/&]|feat\.?|ft\.?|featuring)\s+"#,
            with: "\u{001F}",
            options: [.regularExpression, .caseInsensitive]
        ).split(separator: "\u{001F}").map(String.init)
        var result: [String] = []
        for part in split1 {
            if matches(#"[\u{3400}-\u{9fff}]"#, in: part, caseInsensitive: false) {
                let sub = part.replacingOccurrences(of: #"\s*[/&]\s*"#, with: "\u{001F}", options: .regularExpression)
                    .split(separator: "\u{001F}")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                result.append(contentsOf: sub)
            } else {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
            }
        }
        return result
    }

    private static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"【[^【】]+】|\[[^\[\]]+\]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = try? NSRegularExpression(pattern: #"[（(]([^()（）]+)[）)]"#) {
            let ns = s as NSString
            let allMatches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in allMatches.reversed() {
                let note = ns.substring(with: m.range(at: 1))
                if matches(noisePattern, in: note) || isVariant(note) {
                    if let r = Range(m.range, in: s) { s.replaceSubrange(r, with: " ") }
                }
            }
        }
        s = s.replacingOccurrences(
            of: #"\s+(?:官方)?(?:MV\b|动态歌词|歌词版|Hi[- ]?Res|无损音质|超清修复|\d{3,4}P修复|[248]K修复|官方音频|official\s+(?:music\s+)?(?:video|audio|lyrics?)\b|lyrics?\s+video\b).*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(
            of: #"\s+(?:翻唱者?|演唱者?|主唱|歌手|artist|vocals?)\s*[:：].*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(
            of: #"\s+(?:cover\s+by|翻唱自)\s+.*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(of: #"[丨|｜].*$|\s*“[^”]*”\s*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(
            of: #"\s+(?:live(?:\s+(?:at|in|from)\b.*)?|remix|翻唱版|现场版|伴奏版|加速版|慢速版|纯享版|高清|无损|[248]K|HD)\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(of: #"^[-–—－:：\s]+|[-–—－:：\s]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func performer(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let who = clean(raw).replacingOccurrences(
            of: #"^(?:歌手|演唱|主唱|翻唱|vocals?|artist)\s*[:：]\s*"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        guard !who.isEmpty, who.count <= 64,
              !matches(#"[【】《》「」！？!?,。：:“”~]|^\d+$"#, in: who),
              !matches(promotionPattern, in: who),
              !matches(nonVocalPattern, in: who),
              !matches(noisePattern, in: who),
              !matches(commentaryPattern, in: who),
              !isVariant(who) else { return "" }
        let names = performers(who)
        guard !names.isEmpty, names.count <= 6,
              !names.contains(where: { matches(#"^[\u{3400}-\u{9fff}\s]{10,}$"#, in: $0, caseInsensitive: false) })
        else { return "" }
        return who
    }

    private static func songQuote(_ title: String) -> (before: String, after: String, name: String)? {
        let pattern = title.contains("《") ? #"《([^《》]{1,100})》"# : #"「([^「」]{1,100})」"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = title as NSString
        for match in regex.matches(in: title, range: NSRange(location: 0, length: ns.length)) {
            let before = ns.substring(to: match.range.location)
            let after = ns.substring(from: match.range.location + match.range.length)
            let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if matches(#"(?:专辑|电影|影视剧|电视剧|动画|游戏|改编自|原曲)\s*$"#, in: before)
                || matches(#"^\s*(?:主题曲|片[头尾]曲|插曲|OST\b|[OE]P\d*\b)"#, in: after) {
                continue
            }
            if ns.substring(with: match.range).hasPrefix("「"),
               matches(#"\s[-–—－]\s"#, in: before.trimmingCharacters(in: .whitespacesAndNewlines)) {
                continue
            }
            return (before, after, name)
        }
        return nil
    }

    private static func bracketArtist(_ before: String) -> String {
        let name = firstCapture(#"(?:【([^【】]+)】|\[([^\[\]]+)\])\s*$"#, in: before, group: 1)
            ?? firstCapture(#"(?:【([^【】]+)】|\[([^\[\]]+)\])\s*$"#, in: before, group: 2)
        guard let name, !name.isEmpty,
              !matches(categoryPattern, in: name),
              !matches(#"原[创創]|安利|首播"#, in: name) else { return "" }
        return performer(name)
    }

    private static func partName(_ raw: String, page: Int?) -> String {
        if let regex = try? NSRegularExpression(pattern: #"^(?:P\s*\d{1,4}\s*[-.．、:：\s]+|\d{1,3}\s*[.．、](?!\d)\s*|(\d{1,3})\s+)"#, options: .caseInsensitive) {
            let ns = raw as NSString
            if let match = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let numRange = match.range(at: 1)
                let shouldDrop: Bool
                if numRange.location != NSNotFound {
                    shouldDrop = Int(ns.substring(with: numRange)) == page
                } else {
                    shouldDrop = true
                }
                if shouldDrop {
                    let stripped = ns.substring(from: match.range.length).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stripped.isEmpty { return stripped }
                }
            }
        }
        return raw
    }

    private static func parentArtist(_ parent: String) -> String {
        let cleaned = clean(parent)
        if let who = firstCapture(#"^(.{1,32}?)(?:的)?\s*(?:经典|热门|无损|精选)?\s*(?:歌曲|金曲|单曲|MV|演唱会|现场|音乐|\d+\s*首)\s*(?:精选|合[集辑]|大全|全集|\d+\s*首)"#, in: cleaned),
           !matches(categoryPattern, in: who) {
            return performer(who)
        }
        return ""
    }

    static func credit(
        raw: String,
        parent: String,
        multi: Bool,
        page: Int?,
        duration: Double,
        desc: String,
        vocals: String = "",
        isStaffCover: Bool = false,
        known: Set<String> = []
    ) -> CreditResult {
        let title = (multi ? partName(raw, page: page) : raw)
            .replacingOccurrences(of: "\u{200b}", with: "")
            .replacingOccurrences(of: "\u{feff}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = (multi ? title : "\(title)\n\(String(desc.prefix(1600)))")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cover = firstCapture(#"^(?:翻唱者?|cover\s+by)[ \t]*[:：][ \t]*([^\n。【】《》]+)"#, in: metadata)
        let coverBy = firstCapture(#"\bcover\s+by\b\s*[:：]?\s*([^，,。|【】()（）《》]+)"#, in: title)
            ?? firstCapture(#"【([^【】]{1,16})翻唱】"#, in: title)
        let quoted = songQuote(title)
        let context: String
        if let quoted {
            context = "\(quoted.before) \(quoted.after)"
        } else {
            context = title
        }
        let shared = multi
            && !matches(#"(?:含|收录|原版|原唱|[+、/]|各[种種]版本|多版本|不同版本)"#, in: parent)
            && !matches(#"(?:原版|原唱|录音室版)"#, in: title)
            && !isVariant(context)

        var tags: [String] = []
        for (pattern, label) in versionRules {
            let hit = matches(pattern, in: context)
                || (label == "翻唱" && (isStaffCover || cover != nil || matches(#"^作品类型\s*[:：]\s*原曲翻唱"#, in: metadata)))
                || (shared && label != "合集" && matches(pattern, in: parent))
            if hit { tags.append(label) }
        }
        let anthology = tags.contains("合集") || duration > 1200 || matches(collectionPattern, in: title)
        if anthology || matches(commentaryPattern, in: title) {
            return CreditResult(name: title, singer: "", tags: tags, anthology: anthology)
        }

        let isCover = tags.contains("翻唱")
        let explicit = firstCapture(#"(?:^|[》」【\[])(?:演唱者?|翻唱者?|主唱|vocals?)[ \t]*[:：][ \t]*([^\n。\[\]【】《》]+)"#, in: metadata)
            ?? (!isCover ? firstCapture(#"(?:^|[》」【\[])(?:歌手|artist|singer)[ \t]*[:：][ \t]*([^\n。\[\]【】《》]+)"#, in: metadata) : nil)
        let original = firstCapture(#"【([^【】]{1,16}?)(?:原创|原創)(?:曲|歌曲)?】"#, in: title)
        var singer = [cover, coverBy, vocals.isEmpty ? nil : vocals, explicit, !isCover ? original : nil]
            .compactMap { performer($0) }
            .first(where: { !$0.isEmpty }) ?? ""

        var name = clean(title)
        if name.isEmpty { name = title }

        if let quoted {
            let cleanedQuote = clean(quoted.name)
            name = cleanedQuote.isEmpty ? quoted.name : cleanedQuote
            if singer.isEmpty && !isCover {
                let before = clean(quoted.before)
                let after = clean(quoted.after.components(separatedBy: CharacterSet(charactersIn: "丨|｜【“「")).first ?? "")
                let candidates = [
                    (!matches(categoryPattern, in: before) ? performer(before) : ""),
                    bracketArtist(quoted.before),
                    (!matches(categoryPattern, in: after) ? performer(after) : "")
                ]
                singer = candidates.first(where: { !$0.isEmpty }) ?? ""
            }
        } else {
            name = name.replacingOccurrences(of: #"「[^」]+」.*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let pair = splitPair(name: name, singer: singer, parent: multi ? parent : "", known: known),
               (!pair.singer.isEmpty) && (!isCover || !singer.isEmpty) {
                name = pair.name
                if singer.isEmpty { singer = pair.singer }
            }
        }

        if singer.isEmpty && !isCover && multi {
            singer = parentArtist(parent)
        }
        if matches(#"\bAI\b|AI翻唱|AI歌手|AI声线"#, in: title)
            || (multi && matches(#"AI翻唱|AI歌手|AI声线"#, in: parent)) {
            singer = ""
        }
        if name.isEmpty { name = title }
        let markers = tags.filter { $0 != "MV" && !name.contains("（\($0)）") }
        if !markers.isEmpty {
            name += "（" + markers.joined(separator: "·") + "）"
        }
        return CreditResult(name: name, singer: singer, tags: tags, anthology: anthology)
    }

    private static func splitPair(name: String, singer: String, parent: String, known: Set<String>) -> (name: String, singer: String)? {
        let spacedPattern = #"^(.{1,64}?)\s+[-–—－]\s+(.{1,100})$"#
        let tightPattern = #"^(.{1,64}?)[-–—－](.{1,100})$"#
        let isSpaced = matches(spacedPattern, in: name)
        let pattern = isSpaced ? spacedPattern : tightPattern
        guard let left = firstCapture(pattern, in: name, group: 1)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let right = firstCapture(pattern, in: name, group: 2)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !left.isEmpty, !right.isEmpty else { return nil }
        let firstWord = right.split(separator: " ").first.map(String.init) ?? right
        let inParent: (String) -> Bool = { $0.count > 1 && parent.contains($0) }
        let reverse = !singer.isEmpty ? singer == right :
            (inParent(right) && !inParent(left)) || known.contains(creditKey(name: left, singer: right)) || known.contains(creditKey(name: left, singer: firstWord))
        let forward = !singer.isEmpty ? singer == left :
            (inParent(left) && !inParent(right)) || known.contains(creditKey(name: right, singer: left))
        if reverse && forward { return nil }
        if reverse {
            let resolved = known.contains(creditKey(name: left, singer: firstWord)) ? firstWord : right
            return (left, performer(resolved))
        }
        if forward || (singer.isEmpty && isSpaced) {
            return (right, performer(left))
        }
        return nil
    }
}

// MARK: - Model Converters

enum BilibiliModels {
    static func objectList(_ value: JSONValue?) -> [JSONValue] {
        (value?.array ?? []).filter { $0.object != nil }
    }

    static func identity(of song: ProviderSong) throws -> (bvid: String, cid: String) {
        let handle = song.platformHandle
        let parts = handle.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2,
           let bvid = BilibiliValidators.bv(parts[0]),
           let cid = BilibiliValidators.numberID(parts[1]) {
            return (bvid, cid)
        }
        if let data = song.reference.pluginData,
           let bvid = BilibiliValidators.bv(data["bvid"]?.string),
           let cid = BilibiliValidators.numberID(data["cid"]?.string) {
            return (bvid, cid)
        }
        throw BilibiliError.notFound("缺少有效的 BV 号和分 P 编号")
    }

    static func track(row: JSONValue, part: JSONValue? = nil, known: Set<String> = []) -> ProviderSong? {
        guard let bvid = BilibiliValidators.bv(row["bvid"]?.string ?? row["bv_id"]?.string),
              let cid = BilibiliValidators.numberID(part?["cid"] ?? row["cid"] ?? row["ugc"]?["first_cid"]) else {
            return nil
        }
        let aid = BilibiliValidators.numberID(row["aid"] ?? row["id"]) ?? ""
        let owner = row["owner"] ?? row["upper"] ?? (row["author"]?.object != nil ? row["author"] : nil)
        let mid = BilibiliValidators.numberID(owner?["mid"] ?? row["mid"]) ?? ""
        let uploader = BilibiliValidators.cleanText(owner?["name"] ?? (row["author"]?.object == nil ? row["author"] : nil))
        let parent = BilibiliValidators.cleanText(row["title"])
        let pageCount = max(row["videos"]?.int ?? 0, row["page"]?.int ?? 0, row["pages"]?.array?.count ?? 0)
        let multi = pageCount > 1
        let partTitle = BilibiliValidators.cleanText(part?["part"] ?? part?["title"])
        let rawTitle = (multi && !partTitle.isEmpty) ? partTitle : (parent.isEmpty ? bvid : parent)
        let seconds = BilibiliValidators.parseDurationSeconds(part?["duration"] ?? row["duration"])
        let desc = [row["desc"]?.string, row["description"]?.string, row["intro"]?.string]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty }) ?? ""

        let staffList = multi ? [] : objectList(row["staff"]).filter { member in
            let role = BilibiliValidators.cleanText(member["title"])
            return role.range(of: #"^(?:演唱|主唱|歌手|翻唱|vocals?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let vocals = staffList.map { BilibiliValidators.cleanText($0["name"]) }.filter { !$0.isEmpty }.joined(separator: " / ")
        let isStaffCover = staffList.contains { BilibiliValidators.cleanText($0["title"]) == "翻唱" }

        let parsed = BilibiliTitleParser.credit(
            raw: rawTitle,
            parent: parent,
            multi: multi,
            page: part?["page"]?.int,
            duration: seconds,
            desc: desc,
            vocals: vocals,
            isStaffCover: isStaffCover,
            known: known
        )

        let performerList = BilibiliTitleParser.performers(parsed.singer)
        let artistsArray: [JSONValue]
        let artistDisplay: String
        if !performerList.isEmpty {
            artistsArray = performerList.map { name -> JSONValue in
                if name == uploader && !mid.isEmpty {
                    return ["id": .string(mid), "name": .string(name)]
                }
                return ["id": .null, "name": .string(name)]
            }
            artistDisplay = performerList.joined(separator: " / ")
        } else if !uploader.isEmpty {
            artistsArray = [["id": mid.isEmpty ? .null : .string(mid), "name": .string(uploader)]]
            artistDisplay = uploader
        } else {
            artistsArray = []
            artistDisplay = ""
        }

        let season = row["ugc_season"]
        let albumID: String?
        let albumName: String
        if multi {
            albumID = "parts:\(bvid)"
            albumName = parent
        } else if let sid = BilibiliValidators.numberID(season?["id"]), !mid.isEmpty {
            albumID = "season:\(mid):\(sid)"
            albumName = BilibiliValidators.cleanText(season?["title"])
        } else {
            albumID = nil
            albumName = ""
        }

        let handle = "\(bvid):\(cid)"
        var data: PluginData = [
            PluginData.handleKey: .string(handle),
            "bvid": .string(bvid),
            "cid": .string(cid),
            "aid": .string(aid),
            "mid": .string(mid),
            "uploader": .string(uploader),
            "singer": .string(parsed.singer),
            "versions": .array(parsed.tags.map(JSONValue.string)),
            "anthology": .bool(parsed.anthology),
            "videoTitle": .string(parent),
            "page": .number(Double(part?["page"]?.int ?? 1)),
            "part": .string(partTitle),
            "multi": .bool(multi)
        ]
        if !artistsArray.isEmpty {
            data[BilibiliConstants.artistsKey] = .array(artistsArray)
        }
        if let albumID, !albumID.isEmpty {
            data[BilibiliConstants.albumKey] = ["id": .string(albumID), "name": .string(albumName)]
        }

        let coverURL = BilibiliValidators.normalizeImageURL(part?["first_frame"])
            ?? BilibiliValidators.normalizeImageURL(row["pic"] ?? row["cover"])

        return ProviderSong(
            id: 0,
            name: parsed.name,
            artists: artistDisplay,
            album: albumName,
            coverURL: coverURL,
            duration: seconds,
            reference: .plugin(.bilibili, data),
            fee: 0
        )
    }

    static func parts(of row: JSONValue) -> [ProviderSong] {
        let pages = objectList(row["pages"]).filter { BilibiliValidators.numberID($0["cid"]) != nil }
        if !pages.isEmpty {
            return pages.compactMap { track(row: row, part: $0) }
        }
        if let single = track(row: row) {
            return [single]
        }
        return []
    }

    static func artist(from row: JSONValue) -> ProviderArtist? {
        guard let mid = BilibiliValidators.numberID(row["mid"]) else { return nil }
        let name = BilibiliValidators.cleanText(row["uname"] ?? row["name"])
        guard !name.isEmpty else { return nil }
        let cover = BilibiliValidators.normalizeImageURL(row["upic"] ?? row["face"])
        return ProviderArtist(id: mid, name: name, coverURL: cover, source: .bilibili)
    }

    static func collection(meta: JSONValue, kind: String, mid: String) -> ProviderAlbum? {
        guard let id = BilibiliValidators.numberID(meta["\(kind)_id"] ?? meta["id"]) else { return nil }
        let title = BilibiliValidators.cleanText(meta["name"] ?? meta["title"])
        guard !title.isEmpty else { return nil }
        return ProviderAlbum(
            id: "\(kind):\(mid):\(id)",
            name: title,
            artistName: BilibiliValidators.cleanText(meta["upper"]?["name"] ?? meta["author"]),
            coverURL: BilibiliValidators.normalizeImageURL(meta["cover"]),
            source: .bilibili,
            trackCount: meta["total"]?.int ?? meta["ep_count"]?.int,
            releaseType: kind == "season" ? "合集" : "系列"
        )
    }

    static func collections(from row: JSONValue) -> [ProviderAlbum] {
        var items: [ProviderAlbum] = []
        let pages = objectList(row["pages"]).compactMap { BilibiliValidators.numberID($0["cid"]) }
        let count = pages.isEmpty ? (row["videos"]?.int ?? 0) : Set(pages).count
        if count > 1, let bvid = BilibiliValidators.bv(row["bvid"]?.string) {
            items.append(ProviderAlbum(
                id: "parts:\(bvid)",
                name: BilibiliValidators.cleanText(row["title"]),
                artistName: BilibiliValidators.cleanText(row["owner"]?["name"] ?? row["author"]),
                coverURL: BilibiliValidators.normalizeImageURL(row["pic"] ?? row["cover"]),
                source: .bilibili,
                trackCount: count,
                releaseType: "多 P"
            ))
        }
        if let season = row["ugc_season"],
           let mid = BilibiliValidators.numberID(row["owner"]?["mid"] ?? row["mid"]),
           var album = collection(meta: season, kind: "season", mid: mid) {
            if let eps = seasonEpisodes(group: season, expectedTotal: season["ep_count"]?.int) {
                album.trackCount = eps.count
            }
            items.append(album)
        }
        return items
    }

    static func seasonEpisodes(group: JSONValue, expectedTotal: Int?) -> [JSONValue]? {
        let sections = objectList(group["sections"])
        let episodes = sections.flatMap { objectList($0["episodes"]) }
        if let expectedTotal, episodes.count != expectedTotal { return nil }
        guard !episodes.isEmpty,
              episodes.allSatisfy({ BilibiliValidators.bv($0["bvid"]?.string) != nil && BilibiliValidators.numberID($0["cid"]) != nil })
        else { return nil }
        var seen = Set<String>()
        return episodes.filter { ep in
            let key = "\(ep["bvid"]?.string ?? ""):\(ep["cid"]?.string ?? "")"
            return seen.insert(key).inserted
        }
    }

    static func playlist(
        handle: String,
        title: String,
        coverURL: URL? = nil,
        trackCount: Int = 0,
        ownerID: String? = nil,
        creatorName: String = "",
        creatorAvatar: URL? = nil,
        description: String = "",
        isOwned: Bool? = nil,
        isSubscribed: Bool? = nil,
        isLiked: Bool = false,
        kind: String = "playlist"
    ) -> ProviderPlaylist {
        var data: PluginData = [PluginData.handleKey: .string(handle)]
        if kind != "playlist" { data[BilibiliConstants.kindKey] = .string(kind) }
        if isLiked { data[BilibiliConstants.likedKey] = .bool(true) }
        if !creatorName.isEmpty { data[BilibiliConstants.creatorNameKey] = .string(creatorName) }
        if let creatorAvatar { data[BilibiliConstants.creatorAvatarKey] = .string(creatorAvatar.absoluteString) }
        if !description.isEmpty { data[BilibiliConstants.descriptionKey] = .string(description) }

        var item = ProviderPlaylist(id: 0, name: title, coverURL: coverURL, trackCount: trackCount, source: .bilibili)
        item.reference = .plugin(.bilibili, data)
        item.ownerID = ownerID
        item.isOwned = isOwned
        item.isSubscribed = isSubscribed
        return item
    }

    static func folder(from row: JSONValue, owned: Bool) -> ProviderPlaylist? {
        guard let id = BilibiliValidators.numberID(row["id"]) else { return nil }
        let mid = BilibiliValidators.numberID(row["mid"] ?? row["upper"]?["mid"])
        let isSeason = row["type"]?.int == 21 && mid != nil
        let handle = isSeason ? "season:\(mid!):\(id)" : "fav:\(id)"
        let attr = row["attr"]?.int
        let isLiked = owned && attr != nil && ((attr! & 2) == 0)
        return playlist(
            handle: handle,
            title: BilibiliValidators.cleanText(row["title"]),
            coverURL: BilibiliValidators.normalizeImageURL(row["cover"]),
            trackCount: row["media_count"]?.int ?? 0,
            ownerID: mid,
            creatorName: BilibiliValidators.cleanText(row["upper"]?["name"]),
            creatorAvatar: BilibiliValidators.normalizeImageURL(row["upper"]?["face"]),
            description: BilibiliValidators.cleanText(row["intro"]),
            isOwned: owned,
            isSubscribed: !owned,
            isLiked: isLiked
        )
    }

    static func playlistHandle(of item: ProviderPlaylist) -> String {
        item.reference.pluginData?[PluginData.handleKey]?.string ?? String(item.id)
    }

    // MARK: - DASH Audio Parsing

    static func parseDASHStreams(result: JSONValue, expectedDurationMS: Int?) throws -> [BilibiliAudioStream] {
        if result["is_preview"]?.bool == true || result["isPreview"]?.bool == true
            || result["is_drm"]?.bool == true || (result["drm_tech_type"]?.int ?? 0) > 0
            || (result["has_paid"]?.bool == false && (result["preview_duration"]?.double ?? 0) > 0) {
            throw BilibiliError.noStream("当前账号只能试听或音轨受保护")
        }
        guard let dash = result["dash"] else {
            throw BilibiliError.noStream("没有可用的独立音轨，请检查播放权限")
        }
        let durationMS = Int((result["timelength"]?.double ?? ((dash["duration"]?.double ?? 0) * 1000)).rounded())
        guard durationMS > 0 else {
            throw BilibiliError.noStream("没有可用的独立音轨，请检查播放权限")
        }
        if let expectedDurationMS, expectedDurationMS > 0,
           abs(expectedDurationMS - durationMS) > max(3000, Int(Double(expectedDurationMS) * 0.02)) {
            throw BilibiliError.noStream("分 P 时长不符，已停止取流")
        }

        var rawTracks = objectList(dash["audio"])
        if let flacAudio = dash["flac"]?["audio"], flacAudio.object != nil {
            rawTracks.append(flacAudio)
        }
        if let dolbyList = dash["dolby"]?["audio"]?.array {
            rawTracks.append(contentsOf: dolbyList.filter { $0.object != nil })
        }

        var unique: [String: BilibiliAudioStream] = [:]
        for item in rawTracks {
            let codecs = item["codecs"]?.string ?? ""
            let mime = (item["mimeType"] ?? item["mime_type"])?.string ?? ""
            let trackID = item["id"]?.int ?? 0
            if item["drm"]?.bool == true || item["contentProtection"]?.isNull == false && item["contentProtection"] != nil {
                continue
            }
            if (item["width"]?.int ?? 0) > 0 || (item["height"]?.int ?? 0) > 0 { continue }
            guard mime.lowercased().hasPrefix("audio/mp4") else { continue }

            let codec: BilibiliAudioStream.Codec
            if codecs.lowercased().hasPrefix("mp4a.40.") {
                codec = .aac
            } else if codecs.lowercased() == "flac" || trackID == 30251 {
                codec = .flac
            } else if trackID == 30250 || codecs.lowercased().hasPrefix("ec-3") || codecs.lowercased().hasPrefix("ac-3") {
                codec = .dolby
            } else {
                continue
            }

            let bitrate = Int((item["bandwidth"]?.double ?? 0).rounded())
            guard bitrate > 0, bitrate < 25_000_000 else { continue }

            var urls: [String] = []
            if let base = (item["baseUrl"] ?? item["base_url"])?.string, BilibiliValidators.validMediaURL(base) {
                urls.append(base)
            }
            let backups = (item["backupUrl"] ?? item["backup_url"])?.array ?? []
            for b in backups {
                if let u = b.string, BilibiliValidators.validMediaURL(u), !urls.contains(u) {
                    urls.append(u)
                }
            }
            urls = Array(urls.prefix(4))
            guard !urls.isEmpty else { continue }

            let quality: AudioQuality
            switch codec {
            case .flac:
                quality = trackID == 30251 ? .hires : .lossless
            case .dolby:
                quality = .sky
            case .aac:
                switch trackID {
                case 30216: quality = .standard
                case 30232: quality = .higher
                case 30280: quality = .exhigh
                default:
                    quality = bitrate <= 128_000 ? .standard : (bitrate <= 192_000 ? .higher : .exhigh)
                }
            }

            let key = "\(codec.rawValue):\(trackID > 0 ? trackID : bitrate)"
            unique[key] = BilibiliAudioStream(
                id: trackID,
                codec: codec,
                urls: urls,
                bitrate: bitrate,
                quality: quality,
                actual: quality,
                durationMS: durationMS
            )
        }

        let sorted = unique.values.sorted { $0.bitrate < $1.bitrate }
        var aacStreams = Array(sorted.filter { $0.codec == .aac }.suffix(3))
        let aacTiers: [AudioQuality] = [.standard, .higher, .exhigh]
        if Set(aacStreams.map(\.quality)).count < aacStreams.count {
            aacStreams = aacStreams.enumerated().map { idx, stream in
                BilibiliAudioStream(
                    id: stream.id, codec: stream.codec, urls: stream.urls, bitrate: stream.bitrate,
                    quality: aacTiers[min(idx, aacTiers.count - 1)], actual: stream.actual,
                    durationMS: stream.durationMS
                )
            }
        }
        var ordered = aacStreams
        if let flac = sorted.filter({ $0.codec == .flac }).last {
            ordered.append(flac)
        }
        if let dolby = sorted.filter({ $0.codec == .dolby }).last {
            ordered.append(dolby)
        }
        guard !ordered.isEmpty else {
            throw BilibiliError.noStream("没有可供原生播放器使用的 AAC 或 FLAC 音轨")
        }
        return ordered
    }

    // MARK: - Lyrics Formatting

    static func formatTimedLRC(rows: [(from: Double, content: String)], duration: Double) -> String? {
        guard duration.isFinite, duration > 0 else { return nil }
        var previous = -1
        var lastWords = ""
        var lines: [String] = []
        for row in rows {
            let words = BilibiliValidators.cleanText(row.content)
            guard row.from.isFinite else { return nil }
            let ms = Int((row.from * 1000.0).rounded())
            if words.isEmpty || (ms == previous && words == lastWords) { continue }
            if ms <= previous || ms > Int(((duration + 2) * 1000).rounded()) { return nil }
            previous = ms
            lastWords = words
            let minutes = ms / 60_000
            let seconds = (ms / 1000) % 60
            let millis = ms % 1000
            lines.append(String(format: "[%02d:%02d.%03d]%@", minutes, seconds, millis, words))
        }
        return lines.count >= 3 ? lines.joined(separator: "\n") : nil
    }

    static func parseEmbeddedLRC(_ raw: String, duration: Double) -> String? {
        guard !raw.isEmpty else { return nil }
        var offsetMS = 0.0
        if let regex = try? NSRegularExpression(pattern: #"^\s*\[offset:\s*([+-]?\d+)\s*\]"#, options: [.caseInsensitive, .anchorsMatchLines]) {
            let ns = raw as NSString
            if let m = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) {
                offsetMS = Double(ns.substring(with: m.range(at: 1))) ?? 0
            }
        }
        guard let lineRegex = try? NSRegularExpression(pattern: #"^\s*((?:\[\d{1,3}:[0-5]\d(?:[.:]\d{1,3})?\]\s*)+)(.*)$"#),
              let stampRegex = try? NSRegularExpression(pattern: #"\[(\d+):(\d+)(?:[.:](\d+))?\]"#) else { return nil }
        var rows: [(from: Double, content: String)] = []
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            guard let m = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let text = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let stampsStr = ns.substring(with: m.range(at: 1))
            let sns = stampsStr as NSString
            for sm in stampRegex.matches(in: stampsStr, range: NSRange(location: 0, length: sns.length)) {
                let min = Double(sns.substring(with: sm.range(at: 1))) ?? 0
                let sec = Double(sns.substring(with: sm.range(at: 2))) ?? 0
                let fracStr = sm.range(at: 3).location != NSNotFound ? sns.substring(with: sm.range(at: 3)) : ""
                let padded = fracStr.padding(toLength: 3, withPad: "0", startingAt: 0)
                let fracMS = Double(padded) ?? 0
                let from = min * 60 + sec + (fracMS - offsetMS) / 1000.0
                rows.append((from, text))
            }
        }
        rows.sort { $0.from < $1.from }
        return formatTimedLRC(rows: rows, duration: duration)
    }

    static func parseSubtitleJSON(_ text: String, duration: Double) -> String? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let json = JSONValue(any: obj) else { return nil }
        let rows: [(from: Double, content: String)] = objectList(json["body"]).compactMap { item in
            guard let from = item["from"]?.double else { return nil }
            return (from, item["content"]?.string ?? "")
        }
        return formatTimedLRC(rows: rows, duration: duration)
    }
}
