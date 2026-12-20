import CryptoKit
import Foundation

// Pure-Swift InnerTube JSON parser for YouTube Music.
// Ported from CodaPlugins/youtube-music/src/{tree,items,pages,account,library-page,lyrics,comments,search}.ts.

enum YouTubeMusicKeys {
    static let handle = PluginData.handleKey // "_id"
    static let artists = "_artists"
    static let album = "_album"
    static let liked = "_liked"
    static let kind = "_kind"
    static let creatorName = "_creatorName"
    static let fixed = "_fixed"
    static let setVideoID = "setVideoId"
    static let params = "params"
}

enum YouTubeMusicParser {
    enum LibraryKind {
        case albums
        case artists

        var browseID: String {
            switch self {
            case .albums: return "FEmusic_liked_albums"
            case .artists: return "FEmusic_library_corpus_artists"
            }
        }
    }

    enum PremiumSignal: Equatable {
        case premium
        case free
        case conflict
        case unknown
    }

    struct ParsedCollection {
        var songs: [ProviderSong] = []
        var albums: [ProviderAlbum] = []
        var artists: [ProviderArtist] = []
        var playlists: [ProviderPlaylist] = []
    }

    struct AccountIDs {
        var channel: String
        var handle: String
        var conflict: Bool
    }

    struct AccountItem {
        var name: String
        var channel: String
        var handle: String
        var key: String
        var conflict: Bool
        var disabled: Bool
        var avatarURL: String?
    }

    // MARK: - Precompiled Regexes

    private static let imageURLRegex = try! NSRegularExpression(
        pattern: #"^https://(?:[\w-]+\.)*(?:ytimg\.com|ggpht\.com|googleusercontent\.com)/[^\s\\]+$"#,
        options: .caseInsensitive
    )
    private static let accountTokenRegex = try! NSRegularExpression(pattern: #"^[a-zA-Z0-9_-]{3,128}$"#)
    private static let upsellURLRegex = try! NSRegularExpression(pattern: #"(?:^|/)(?:music_)?premium(?:[/?#]|$)"#, options: .caseInsensitive)
    private static let upsellTextRegex = try! NSRegularExpression(
        pattern: #"(?:get|try|upgrade\s+to)\s+(?:youtube\s+)?(?:music\s+)?premium|(?:获取|獲取|取得|订阅|訂閱).*premium|升级|升級|试用|試用"#,
        options: .caseInsensitive
    )
    private static let paidURLRegex = try! NSRegularExpression(pattern: #"(?:^|/)paid_memberships(?:[/?#]|$)"#, options: .caseInsensitive)
    private static let paidTextRegex = try! NSRegularExpression(
        pattern: #"paid memberships|purchases and memberships|manage membership|付费会员|付費會員|会员资格|會員資格|购买内容和会员|購買內容和會員"#,
        options: .caseInsensitive
    )
    private static let bidiControlRegex = try! NSRegularExpression(pattern: #"[\u200e\u200f\u2066-\u2069]"#)
    private static let handleRegex = try! NSRegularExpression(pattern: #"^@[^\s@/\\?#\x00-\x1f\x7f]{1,128}$"#)
    private static let channelIDRegex = try! NSRegularExpression(pattern: #"^UC[\w-]{22}$"#)
    private static let durationRegex = try! NSRegularExpression(pattern: #"^\d{1,3}:[0-5]\d(?::[0-5]\d)?$"#)
    private static let plainArtistIgnoreRegex = try! NSRegularExpression(
        pattern: #"^(?:song|video|music video|歌曲|视频|影片|音樂影片|音乐视频|.+ (?:plays|views)|\d[\d.,]*[万萬億亿]?(?:次播放|次观看|次觀看))$"#,
        options: .caseInsensitive
    )
    private static let plainArtistSepRegex = try! NSRegularExpression(pattern: #"^[\s•·&,+/、]+$"#)
    private static let newlineRegex = try! NSRegularExpression(pattern: #"[\r\n]+"#)
    private static let commentCountRegex = try! NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)\s*([KMB万萬亿億]?)$"#, options: .caseInsensitive)
    private static let relativeDateRegex = try! NSRegularExpression(
        pattern: #"(\d+)\s*(second|minute|hour|day|week|month|year|秒|分钟|分鐘|小时|小時|天|周|週|个月|個月|年)"#,
        options: .caseInsensitive
    )

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    // MARK: - Basic Tree Helpers

    static func str(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func rows(_ value: Any?) -> [[String: Any]] {
        (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    static func findAll(_ root: Any?, keys: Set<String>, maxDepth: Int = 50) -> [[String: Any]] {
        var result: [[String: Any]] = []
        func visit(_ node: Any?, _ depth: Int) {
            guard depth <= maxDepth, let node else { return }
            if let arr = node as? [Any] {
                for item in arr { visit(item, depth + 1) }
            } else if let dict = node as? [String: Any] {
                for (key, value) in dict {
                    if keys.contains(key) {
                        if let matched = value as? [String: Any] { result.append(matched) }
                    } else if value is [String: Any] || value is [Any] {
                        visit(value, depth + 1)
                    }
                }
            }
        }
        visit(root, 0)
        return result
    }

    static func first(_ root: Any?, keys: String...) -> [String: Any]? {
        findAll(root, keys: Set(keys)).first
    }

    static func label(_ value: Any?) -> String {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let dict = value as? [String: Any] else { return "" }
        if let simple = dict["simpleText"] as? String, !simple.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return simple.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let content = dict["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let runs = rows(dict["runs"])
        if !runs.isEmpty {
            return runs.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    static func imageURL(_ value: Any?) -> String? {
        let url = str(value)
        guard !url.isEmpty else { return nil }
        return hasMatch(imageURLRegex, in: url) ? url : nil
    }

    static func cover(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        let t = (dict["thumbnailRenderer"] ?? dict["thumbnail"] ?? dict["thumbnails"] ?? dict)
        var images: [[String: Any]] = []
        if let td = t as? [String: Any] {
            if let mtr = td["musicThumbnailRenderer"] as? [String: Any],
               let thumb = mtr["thumbnail"] as? [String: Any] {
                images = rows(thumb["thumbnails"])
            } else if let thumbs = td["thumbnails"] {
                images = rows(thumbs)
            }
        } else {
            images = rows(t)
        }
        let sorted = images.sorted { (positive($0["width"]) ?? 0) > (positive($1["width"]) ?? 0) }
        return sorted.compactMap { imageURL($0["url"]) }.first
    }

    static func positive(_ value: Any?) -> Int? {
        if let n = value as? Int { return n > 0 ? n : nil }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let v = n.intValue
            return v > 0 ? v : nil
        }
        if let s = value as? String, let v = Int(s), v > 0 { return v }
        return nil
    }

    static func listID(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    static func videoID(_ value: Any?) -> String {
        let s = str(value)
        guard s.count == 11 else { return "" }
        let valid = s.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
        return valid ? s : ""
    }

    static func pageType(_ ep: [String: Any]?) -> String {
        guard let ep,
              let configs = ep["browseEndpointContextSupportedConfigs"] as? [String: Any],
              let music = configs["browseEndpointContextMusicConfig"] as? [String: Any] else { return "" }
        return str(music["pageType"])
    }

    // MARK: - Account, Identity & Multi-Signal Premium Detection

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func accountKey(_ value: Any?) -> String {
        let raw = str(value)
        guard !raw.isEmpty else { return "" }
        let parts = raw.components(separatedBy: "||")
        guard parts.count <= 2 else { return "" }
        for part in parts where !part.isEmpty {
            guard hasMatch(accountTokenRegex, in: part) else { return "" }
        }
        let id = !parts[0].isEmpty ? parts[0] : (parts.count > 1 ? parts[1] : "")
        let lower = id.lowercased()
        guard !id.isEmpty, lower != "null", lower != "undefined", lower != "unknown",
              !id.allSatisfy({ $0 == "0" }) else { return "" }
        let digest = sha256Hex("youtube-music/account/v1/" + id)
        return digest.count == 64 ? "ytm-" + digest : ""
    }

    static func responseKey(_ data: [String: Any]) -> String {
        guard let ctx = data["responseContext"] as? [String: Any],
              let main = ctx["mainAppWebResponseContext"] as? [String: Any] else { return "" }
        return accountKey(main["datasyncId"] ?? main["dataSyncId"])
    }

    static func signedIn(_ data: [String: Any]) -> Bool? {
        guard let ctx = data["responseContext"] as? [String: Any] else { return nil }
        let main = ctx["mainAppWebResponseContext"] as? [String: Any]
        let loggedOut = main?["loggedOut"]
        var isLoggedOut: Bool? = nil
        if let b = loggedOut as? Bool { isLoggedOut = b }
        else if let s = loggedOut as? String {
            if s == "true" { isLoggedOut = true }
            else if s == "false" { isLoggedOut = false }
        }

        let feedback = rows(ctx["serviceTrackingParams"]).filter { str($0["service"]) == "GFEEDBACK" }
        let flags = feedback.flatMap { rows($0["params"]) }.filter { str($0["key"]) == "logged_in" }

        let hasFalse = flags.contains { p in
            if let b = p["value"] as? Bool { return !b }
            if let n = p["value"] as? Int { return n == 0 }
            if let s = p["value"] as? String { return s == "0" || s.lowercased() == "false" }
            return false
        }
        let hasTrue = flags.contains { p in
            if let b = p["value"] as? Bool { return b }
            if let n = p["value"] as? Int { return n == 1 }
            if let s = p["value"] as? String { return s == "1" || s.lowercased() == "true" }
            return false
        }

        if isLoggedOut == true || hasFalse { return false }
        if isLoggedOut == false || hasTrue { return true }
        return nil
    }

    private static let trackingServices: Set<String> = ["GFEEDBACK", "CSI", "ECATCHER"]
    private static let premiumParamKeys: Set<String> = ["is_premium", "yt_premium", "paid_member", "ytm_premium"]
    private static let paidIcons: Set<String> = ["PAID_MEMBERSHIPS", "MEMBERSHIP", "MONETIZATION_ON", "YOUTUBE_MUSIC_PREMIERE"]

    static func premiumFromContext(_ data: [String: Any]) -> PremiumSignal {
        guard let ctx = data["responseContext"] as? [String: Any] else { return .unknown }
        let main = ctx["mainAppWebResponseContext"] as? [String: Any]
        let ext = (ctx["webResponseContextExtensionData"] as? [String: Any])?["ytConfigData"] as? [String: Any]
        let primary = main?["isPremium"] as? Bool
        let secondary = ext?["isPremium"] as? Bool
        if let p = primary, let s = secondary, p != s { return .conflict }
        if let p = primary { return p ? .premium : .free }
        if let s = secondary { return s ? .premium : .free }

        var values = Set<Bool>()
        for entry in rows(ctx["serviceTrackingParams"]) {
            guard trackingServices.contains(str(entry["service"])) else { continue }
            for param in rows(entry["params"]) {
                guard premiumParamKeys.contains(str(param["key"]).lowercased()) else { continue }
                let v = param["value"]
                if let b = v as? Bool { values.insert(b) }
                else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                    if n.intValue == 1 { values.insert(true) }
                    else if n.intValue == 0 { values.insert(false) }
                } else if let s = v as? String {
                    let lower = s.lowercased()
                    if lower == "1" || lower == "true" { values.insert(true) }
                    else if lower == "0" || lower == "false" { values.insert(false) }
                }
            }
        }
        if values.count > 1 { return .conflict }
        if let only = values.first { return only ? .premium : .free }
        return .unknown
    }

    static func premiumFromMenu(_ data: [String: Any]) -> Bool? {
        switch premiumFromContext(data) {
        case .premium: return true
        case .free: return false
        case .conflict: return nil
        case .unknown: break
        }
        var paid = false
        for item in findAll(data, keys: ["compactLinkRenderer", "compactLink", "menuServiceItemRenderer"]) {
            let endpoint = (item["navigationEndpoint"] ?? item["serviceEndpoint"]) as? [String: Any]
            let urlEndpoint = endpoint?["urlEndpoint"] as? [String: Any]
            let webCmd = (endpoint?["commandMetadata"] as? [String: Any])?["webCommandMetadata"] as? [String: Any]
            let url = !str(urlEndpoint?["url"]).isEmpty ? str(urlEndpoint?["url"]) : str(webCmd?["url"])
            let browse = endpoint?["browseEndpoint"] as? [String: Any]
            let titleText = label(item["title"])
            let text = titleText.isEmpty ? label(item["text"]) : titleText
            let icon = str((item["icon"] as? [String: Any])?["iconType"])
            let spUpsell = str(browse?["browseId"]) == "SPunlimited" && (endpoint?["offerParams"] != nil || browse?["offerParams"] != nil)

            if hasMatch(upsellURLRegex, in: url)
                || spUpsell
                || hasMatch(upsellTextRegex, in: text) {
                return false
            }
            if hasMatch(paidURLRegex, in: url)
                || paidIcons.contains(icon)
                || hasMatch(paidTextRegex, in: text) {
                paid = true
            }
        }
        return paid ? true : nil
    }

    static func accountRenderers(_ data: [String: Any]) -> (headers: [[String: Any]], items: [[String: Any]]) {
        let known: Set<String> = [
            "multiPageMenuRenderer", "channelSwitcherPageRenderer", "accountSectionListRenderer",
            "accountItemSectionRenderer", "googleAccountHeaderRenderer", "activeAccountHeaderRenderer",
            "accountItem", "accountItemRenderer", "messageRenderer", "signInEndpoint", "selectText",
            "getMultiPageMenuAction", "updateChannelSwitcherPageAction"
        ]
        let containers: Set<String> = [
            "header", "contents", "actions", "continuationContents",
            "onResponseReceivedActions", "onResponseReceivedCommands", "onResponseReceivedEndpoints",
            "openPopupAction", "newChannelSwitcherAction"
        ]
        let metadata: Set<String> = [
            "responseContext", "trackingParams", "clickTrackingParams",
            "loggingDirectives", "commandMetadata", "frameworkUpdates", "playbackTracking"
        ]

        var headers: [[String: Any]] = []
        var items: [[String: Any]] = []

        func visit(_ node: Any?, _ depth: Int) {
            guard depth <= 50, let node else { return }
            if let arr = node as? [Any] {
                for item in arr { visit(item, depth + 1) }
                return
            }
            guard let dict = node as? [String: Any] else { return }
            for (field, value) in dict {
                if metadata.contains(field) { continue }
                if depth == 0 && !containers.contains(field) && !known.contains(field) { continue }
                if field == "signInEndpoint" || field == "messageRenderer" || field == "selectText" { continue }
                if field == "activeAccountHeaderRenderer", let h = value as? [String: Any] {
                    headers.append(h)
                } else if (field == "accountItem" || field == "accountItemRenderer"), let item = value as? [String: Any] {
                    items.append(item)
                }
                visit(value, depth + 1)
            }
        }

        visit(data, 0)
        for root in [data["menu"], data["popup"], (data["popup"] as? [String: Any])?["popupContent"], data["popupContent"]] {
            if let dict = root as? [String: Any], let m = dict["multiPageMenuRenderer"] {
                visit(["multiPageMenuRenderer": m], 1)
            }
        }
        if let page = data["page"] as? [String: Any], let cs = page["channelSwitcherPageRenderer"] {
            visit(["channelSwitcherPageRenderer": cs], 1)
        }
        for section in rows(data["sections"]) {
            if let asl = section["accountSectionListRenderer"] {
                visit(["accountSectionListRenderer": asl], 1)
            }
        }
        return (headers, items)
    }

    private static func cleanHandle(_ value: Any?) -> String {
        let stripped = replace(bidiControlRegex, in: label(value), with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasMatch(handleRegex, in: stripped) else { return "" }
        return stripped
    }

    static func accountIDs(_ row: [String: Any]) -> AccountIDs {
        var endpoints: [[String: Any]] = []
        if let nav = row["navigationEndpoint"] as? [String: Any] { endpoints.append(nav) }
        if let handleObj = row["channelHandle"] as? [String: Any] {
            for run in rows(handleObj["runs"]) {
                if let nav = run["navigationEndpoint"] as? [String: Any] { endpoints.append(nav) }
            }
        }
        var channels: [String] = []
        var seen = Set<String>()
        let candidates = [row["channelId"]] + endpoints.map { ($0["browseEndpoint"] as? [String: Any])?["browseId"] }
        for candidate in candidates {
            let id = str(candidate)
            guard !id.isEmpty,
                  hasMatch(channelIDRegex, in: id),
                  seen.insert(id).inserted else { continue }
            channels.append(id)
        }
        return AccountIDs(channel: channels.first ?? "", handle: cleanHandle(row["channelHandle"]), conflict: channels.count > 1)
    }

    static func accountItems(_ data: [String: Any]) -> (present: Bool, selected: [AccountItem]) {
        let (_, items) = accountRenderers(data)
        let selectedRows = items.filter { row in
            (row["isSelected"] as? Bool) == true || (row["isSelected"] as? String) == "true"
        }
        let parsed = selectedRows.map { row -> AccountItem in
            let ids = accountIDs(row)
            var keys: [String] = []
            var seenKeys = Set<String>()
            for ep in findAll(row, keys: ["selectActiveIdentityEndpoint"]) {
                for token in rows(ep["supportedTokens"]) {
                    let sync = accountKey((token["datasyncIdToken"] as? [String: Any])?["datasyncIdToken"])
                    let page = accountKey((token["pageIdToken"] as? [String: Any])?["pageId"])
                    if !sync.isEmpty && seenKeys.insert(sync).inserted { keys.append(sync) }
                    if !page.isEmpty && seenKeys.insert(page).inserted { keys.append(page) }
                }
            }
            let h = !ids.handle.isEmpty ? ids.handle : cleanHandle(row["accountByline"])
            let disabled = (row["isDisabled"] as? Bool) == true || (row["isDisabled"] as? String) == "true"
            return AccountItem(
                name: label(row["accountName"]),
                channel: ids.channel,
                handle: h,
                key: keys.first ?? "",
                conflict: ids.conflict || keys.count > 1,
                disabled: disabled,
                avatarURL: cover(row["accountPhoto"])
            )
        }
        return (!items.isEmpty, parsed)
    }

    static func selectedIdentity(_ selected: [AccountItem]) -> AccountItem? {
        guard !selected.isEmpty else { return nil }
        if selected.count == 1 { return selected[0] }
        var current = selected[0]
        let hasSharedKey = !current.key.isEmpty && selected.allSatisfy { $0.key == current.key }
        let hasSharedChannel = !current.channel.isEmpty && selected.allSatisfy { $0.channel == current.channel }
        let hasSharedHandle = !current.handle.isEmpty && selected.allSatisfy { $0.handle == current.handle }
        guard hasSharedKey || hasSharedChannel || hasSharedHandle else { return nil }
        let keys = Set(selected.map(\.key).filter { !$0.isEmpty })
        let channels = Set(selected.map(\.channel).filter { !$0.isEmpty })
        let handles = Set(selected.map(\.handle).filter { !$0.isEmpty })
        let names = Set(selected.map(\.name).filter { !$0.isEmpty })
        guard keys.count <= 1, channels.count <= 1, handles.count <= 1, names.count <= 1 else { return nil }
        current.key = keys.first ?? ""
        current.channel = channels.first ?? ""
        current.handle = handles.first ?? ""
        current.name = names.first ?? ""
        return current
    }

    // MARK: - Item Parsing (Songs, Albums, Artists, Playlists)

    private static func parseDurationMS(_ value: String) -> Int? {
        let cleaned = replace(bidiControlRegex, in: value, with: "")
            .replacingOccurrences(of: "：", with: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasMatch(durationRegex, in: cleaned) else {
            return nil
        }
        let parts = cleaned.split(separator: ":").compactMap { Int($0) }
        return parts.reduce(0) { $0 * 60 + $1 } * 1000
    }

    private static func songDurationMS(_ row: [String: Any], info: [[String: Any]]) -> Int? {
        let fixed = rows(row["fixedColumns"]).compactMap {
            ($0["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any])?["text"]
        }
        var fields: [Any] = []
        if let lt = row["lengthText"] { fields.append(lt) }
        fields.append(contentsOf: fixed)
        fields.append(contentsOf: info)
        for field in fields {
            let text = label(field)
            if let lastPart = text.components(separatedBy: " • ").last, let ms = parseDurationMS(lastPart) { return ms }
            if let lastPart = text.components(separatedBy: " · ").last, let ms = parseDurationMS(lastPart) { return ms }
            if let dict = field as? [String: Any] {
                for run in rows(dict["runs"]) where run["navigationEndpoint"] == nil {
                    if let ms = parseDurationMS(str(run["text"])) { return ms }
                }
            }
        }
        if let sec = positive(row["lengthSeconds"]) { return sec * 1000 }
        return nil
    }

    private static func plainArtist(_ field: [String: Any]?) -> String {
        guard let field else { return "" }
        let runs = rows(field["runs"])
        for run in (runs.isEmpty ? [field] : runs) {
            if run["navigationEndpoint"] != nil { return "" }
            let raw = !str(run["text"]).isEmpty ? str(run["text"]) : label(run)
            for part in raw.components(separatedBy: " • ") {
                let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty || parseDurationMS(text) != nil { continue }
                if hasMatch(plainArtistSepRegex, in: text) { continue }
                if hasMatch(plainArtistIgnoreRegex, in: text) { continue }
                return text
            }
        }
        return ""
    }

    static func credits(_ runs: [[String: Any]]) -> [(id: String?, name: String)] {
        var names: [(id: String?, name: String)] = []
        var seen = Set<String>()
        for run in runs {
            let ep = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
            let name = str(run["text"])
            let browseID = str(ep?["browseId"])
            if !name.isEmpty && (browseID.hasPrefix("UC") || pageType(ep).hasSuffix("_ARTIST")) {
                let key = browseID.isEmpty ? name : browseID
                if seen.insert(key).inserted {
                    names.append((browseID.isEmpty ? nil : browseID, name))
                }
            }
        }
        return names
    }

    static func makeSong(videoID vid: String, title: String, artists: [(id: String?, name: String)],
                         fallbackArtist: String = "", albumID: String? = nil, albumName: String = "",
                         coverURL: String?, durationMS: Int?, setVideoID: String? = nil) -> ProviderSong {
        var data: PluginData = [
            YouTubeMusicKeys.handle: .string(vid)
        ]
        if let setVideoID, !setVideoID.isEmpty {
            data[YouTubeMusicKeys.setVideoID] = .string(setVideoID)
        }
        if !artists.isEmpty {
            data[YouTubeMusicKeys.artists] = .array(artists.map {
                ["id": $0.id.map(JSONValue.string) ?? .null, "name": .string($0.name)]
            })
        }
        if let albumID, !albumID.isEmpty {
            data[YouTubeMusicKeys.album] = ["id": .string(albumID), "name": .string(albumName)]
        }
        let artistString = artists.isEmpty ? fallbackArtist : artists.map(\.name).joined(separator: " / ")
        let stableID = PlatformCatalogStore.identifier(provider: .youtubeMusic, kind: "song", value: vid)
        return ProviderSong(
            id: stableID,
            name: title,
            artists: artistString,
            album: albumName,
            coverURL: coverURL.flatMap(URL.init(string:)),
            duration: Double(durationMS ?? 0) / 1000.0,
            reference: .plugin(.youtubeMusic, data),
            fee: 0
        )
    }

    static func makePlaylist(id pid: String, title: String, coverURL: String?, trackCount: Int = 0,
                             creatorName: String? = nil, isLiked: Bool = false, isOwned: Bool? = nil,
                             isSubscribed: Bool? = nil, ownerID: String? = nil,
                             kind: String = "playlist", params: String? = nil) -> ProviderPlaylist {
        var data: PluginData = [YouTubeMusicKeys.handle: .string(pid)]
        if kind != "playlist" { data[YouTubeMusicKeys.kind] = .string(kind) }
        if isLiked { data[YouTubeMusicKeys.liked] = .bool(true) }
        if let creatorName, !creatorName.isEmpty { data[YouTubeMusicKeys.creatorName] = .string(creatorName) }
        if let params, !params.isEmpty { data[YouTubeMusicKeys.params] = .string(params) }
        if kind == "radio" || kind == "chart" { data[YouTubeMusicKeys.fixed] = .bool(true) }
        let stableID = PlatformCatalogStore.identifier(provider: .youtubeMusic, kind: kind, value: pid)
        var playlist = ProviderPlaylist(
            id: stableID,
            name: title,
            coverURL: coverURL.flatMap(URL.init(string:)),
            trackCount: trackCount,
            source: .youtubeMusic
        )
        playlist.reference = .plugin(.youtubeMusic, data)
        playlist.ownerID = ownerID
        playlist.isOwned = isOwned
        playlist.isSubscribed = isSubscribed
        return playlist
    }

    static func parseItems(_ root: Any?, library: LibraryKind? = nil) -> ParsedCollection {
        var result = ParsedCollection()
        let renderers: Set<String> = ["musicResponsiveListItemRenderer", "musicTwoRowItemRenderer", "playlistPanelVideoRenderer"]
        for r in findAll(root, keys: renderers) {
            let flex = rows(r["flexColumns"]).compactMap {
                ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any]
            }
            let heading = flex.first ?? (r["title"] as? [String: Any])
            let title = label(heading)
            if title.isEmpty { continue }

            let headingRuns = rows(heading?["runs"])
            let endpoint = (r["navigationEndpoint"] as? [String: Any]) ?? (headingRuns.first?["navigationEndpoint"] as? [String: Any])
            let titleBrowse = headingRuns.compactMap { ($0["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any] }
                .first { !str($0["browseId"]).isEmpty }
            let browse = (library == .albums ? titleBrowse : nil) ?? (endpoint?["browseEndpoint"] as? [String: Any]) ?? titleBrowse
            let browseID = str(browse?["browseId"])
            let type = pageType(browse)

            var info: [[String: Any]] = Array(flex.dropFirst())
            for key in ["longBylineText", "shortBylineText", "subtitle"] {
                if let d = r[key] as? [String: Any] { info.append(d) }
            }
            let allRuns = info.flatMap { rows($0["runs"]) }
            let coverURL = cover(r)
            let artists = credits(allRuns)
            let watch = endpoint?["watchEndpoint"] as? [String: Any]
            let list = endpoint?["watchPlaylistEndpoint"] as? [String: Any]
            let overlayBtn = ((r["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any])
                .flatMap { ($0["content"] as? [String: Any])?["musicPlayButtonRenderer"] as? [String: Any] }
            let overlayWatch = (overlayBtn?["playNavigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
            let playlistItemData = r["playlistItemData"] as? [String: Any]

            let vid = [
                playlistItemData?["videoId"],
                r["videoId"],
                watch?["videoId"],
                (headingRuns.first?["navigationEndpoint"] as? [String: Any]).flatMap { ($0["watchEndpoint"] as? [String: Any])?["videoId"] },
                (browseID.isEmpty && list == nil) ? overlayWatch?["videoId"] : nil
            ].compactMap { v -> String? in
                let id = videoID(v)
                return id.isEmpty ? nil : id
            }.first ?? ""

            if !browseID.isEmpty && (type.hasSuffix("_ALBUM") || browseID.hasPrefix("MPRE")) {
                let artistName = artists.isEmpty ? plainArtist(info.first) : artists.map(\.name).joined(separator: " / ")
                result.albums.append(ProviderAlbum(
                    id: browseID,
                    name: title,
                    artistName: artistName,
                    coverURL: coverURL.flatMap(URL.init(string:)),
                    source: .youtubeMusic
                ))
            } else if !browseID.isEmpty && (type.hasSuffix("_ARTIST") || (browseID.hasPrefix("UC") && (!type.contains("USER") || library == .artists))) {
                result.artists.append(ProviderArtist(
                    id: browseID,
                    name: title,
                    coverURL: coverURL.flatMap(URL.init(string:)),
                    source: .youtubeMusic
                ))
            } else if browseID.hasPrefix("VL") || type.hasSuffix("_PLAYLIST") || list?["playlistId"] != nil || (vid.isEmpty && watch?["playlistId"] != nil) {
                let rawPID = !browseID.isEmpty ? browseID : str(list?["playlistId"] ?? watch?["playlistId"])
                let pid = listID(rawPID)
                if pid.isEmpty || pid == "SE" { continue }
                let owned = findAll(r["menu"], keys: ["playlistEditorEndpoint"]).contains { str($0["playlistId"]) == pid }
                    || first(r["menu"], keys: "playlistDeleteEndpoint", "deletePlaylistEndpoint") != nil
                let isRadio = browseID.isEmpty && (list != nil || watch != nil)
                result.playlists.append(makePlaylist(
                    id: pid,
                    title: title,
                    coverURL: coverURL,
                    creatorName: artists.first?.name,
                    isLiked: pid == "LM",
                    isOwned: owned ? true : nil,
                    kind: isRadio ? "radio" : "playlist",
                    params: str(browse?["params"]).isEmpty ? nil : str(browse?["params"])
                ))
            } else if !vid.isEmpty && !type.contains("PODCAST") {
                let albumRun = allRuns.first { run in
                    let alb = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    let aid = str(alb?["browseId"])
                    return !str(run["text"]).isEmpty && (aid.hasPrefix("MPRE") || pageType(alb).hasSuffix("_ALBUM"))
                }
                let albumID = albumRun.flatMap { str((($0["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"]) }
                let albumName = albumRun.map { str($0["text"]) } ?? ""
                let durationMS = songDurationMS(r, info: info)
                let setID = str(playlistItemData?["playlistSetVideoId"] ?? r["playlistSetVideoId"])
                result.songs.append(makeSong(
                    videoID: vid,
                    title: title,
                    artists: artists,
                    fallbackArtist: artists.isEmpty ? plainArtist(info.first) : "",
                    albumID: albumID,
                    albumName: albumName,
                    coverURL: coverURL,
                    durationMS: durationMS,
                    setVideoID: setID.isEmpty ? nil : setID
                ))
            }
        }
        return result
    }

    // MARK: - Pagination, Shelves, Headers & Library Pages

    static func token(_ root: [String: Any]) -> String {
        if let continuations = root["continuations"] as? [Any], let firstC = continuations.first as? [String: Any] {
            let next = str((firstC["nextContinuationData"] as? [String: Any])?["continuation"])
            if !next.isEmpty { return next }
            let radio = str((firstC["nextRadioContinuationData"] as? [String: Any])?["continuation"])
            if !radio.isEmpty { return radio }
        }
        let items = rows(root["contents"] ?? root["items"] ?? root["continuationItems"])
        if let tail = items.last, let contItem = tail["continuationItemRenderer"] as? [String: Any],
           let cmd = first(contItem, keys: "continuationCommand") {
            return str(cmd["token"])
        }
        return ""
    }

    static func shelf(_ data: [String: Any], playlist: Bool = false) -> [String: Any]? {
        if let c = data["continuationContents"] as? [String: Any] {
            if let s = c["musicShelfContinuation"] as? [String: Any] { return s }
            if let s = c["musicPlaylistShelfContinuation"] as? [String: Any] { return s }
            if let s = c["gridContinuation"] as? [String: Any] { return s }
            if let s = c["sectionListContinuation"] as? [String: Any] { return s }
        }
        if let actions = data["onResponseReceivedActions"] ?? data["onResponseReceivedEndpoints"],
           let found = first(actions, keys: "appendContinuationItemsAction", "reloadContinuationItemsCommand") {
            return found
        }
        if playlist {
            return first(data, keys: "musicPlaylistShelfRenderer", "musicShelfRenderer")
        }
        return first(data, keys: "musicShelfRenderer", "gridRenderer", "musicPlaylistShelfRenderer")
    }

    static func header(_ data: [String: Any]) -> [String: Any] {
        first(data, keys: "musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer",
              "musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer", "musicHeaderRenderer") ?? [:]
    }

    static func headerDescription(_ h: [String: Any]) -> String? {
        let nested = ((h["description"] as? [String: Any])?["musicDescriptionShelfRenderer"] as? [String: Any])?["description"]
        let text = label(nested ?? h["description"])
        return text.isEmpty ? nil : text
    }

    static func watchTabID(_ data: [String: Any], kind: String) -> String {
        for tab in findAll(data["contents"], keys: ["tabRenderer"]) {
            let ep = (tab["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
            if pageType(ep) == "MUSIC_PAGE_TYPE_TRACK_" + kind {
                return str(ep?["browseId"])
            }
        }
        return ""
    }

    static func parseLibraryPage(_ data: [String: Any], kind: LibraryKind) -> (albums: [ProviderAlbum], artists: [ProviderArtist], next: String, bodyToken: Bool) {
        let browseID = kind.browseID
        let root: Any
        if let cont = data["continuationContents"] {
            root = cont
        } else {
            let actions = [data["onResponseReceivedActions"], data["onResponseReceivedEndpoints"], data["onResponseReceivedCommands"]]
                .flatMap(rows)
                .filter { $0["appendContinuationItemsAction"] != nil || $0["reloadContinuationItemsCommand"] != nil }
            if let action = actions.first {
                root = action
            } else {
                let contents = (data["contents"] as? [String: Any]) ?? data
                let page = (contents["singleColumnBrowseResultsRenderer"] as? [String: Any])
                    ?? (contents["twoColumnBrowseResultsRenderer"] as? [String: Any])
                    ?? contents
                if let rawTabs = page["tabs"] {
                    let tabs = rows(rawTabs).compactMap { $0["tabRenderer"] as? [String: Any] }
                    let matching = tabs.filter {
                        str((($0["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"]) == browseID
                    }
                    let active = tabs.filter { ($0["selected"] as? Bool) == true || ($0["selected"] as? String) == "true" }
                    let tab = matching.first ?? active.first ?? tabs.first { $0["content"] != nil }
                    root = tab?["content"] ?? page["secondaryContents"] ?? page
                } else {
                    root = page["secondaryContents"] ?? page
                }
            }
        }

        let containerKeys = [
            "sectionListRenderer", "itemSectionRenderer", "gridRenderer", "musicShelfRenderer",
            "musicPlaylistShelfRenderer", "sectionListContinuation", "gridContinuation",
            "musicShelfContinuation", "musicPlaylistShelfContinuation",
            "appendContinuationItemsAction", "reloadContinuationItemsCommand"
        ]
        var albums: [ProviderAlbum] = []
        var artists: [ProviderArtist] = []
        var next = ""
        var bodyToken = false

        func visit(_ entry: Any?, _ depth: Int) {
            guard depth <= 12, let entry else { return }
            if let arr = entry as? [Any] {
                for child in arr { visit(child, depth + 1) }
                return
            }
            guard let dict = entry as? [String: Any] else { return }
            if let key = containerKeys.first(where: { dict[$0] != nil }),
               let block = dict[key] as? [String: Any] {
                let cursor = token(block)
                if !cursor.isEmpty {
                    next = cursor
                    bodyToken = (block["continuations"] as? [Any])?.isEmpty ?? true
                }
                let children = (block["contents"] ?? block["items"] ?? block["continuationItems"]) as? [Any] ?? []
                for child in children { visit(child, depth + 1) }
                return
            }
            if dict["musicResponsiveListItemRenderer"] != nil || dict["musicTwoRowItemRenderer"] != nil {
                let parsed = parseItems(dict, library: kind)
                albums.append(contentsOf: parsed.albums)
                artists.append(contentsOf: parsed.artists)
            }
        }

        visit(root, 0)
        return (albums, artists, next, bodyToken)
    }

    // MARK: - Search URL Import

    static func isYouTubeLink(_ input: String) -> Bool {
        let lower = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://youtube.com/")
            || lower.hasPrefix("https://www.youtube.com/")
            || lower.hasPrefix("https://music.youtube.com/")
            || lower.hasPrefix("https://m.youtube.com/")
            || lower.hasPrefix("https://youtu.be/")
    }

    static func youtubeLinkVideoID(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" {
            let segment = url.pathComponents.dropFirst().first ?? ""
            let id = videoID(segment)
            return id.isEmpty ? nil : id
        }
        if ["youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com"].contains(host),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = components.queryItems?.first(where: { $0.name == "v" })?.value {
            let id = videoID(v)
            return id.isEmpty ? nil : id
        }
        return nil
    }

    // MARK: - Lyrics & Comments Parsing

    private static func lrcTimestamp(ms: Int) -> String {
        let minutes = ms / 60_000
        let seconds = (ms / 1000) % 60
        let millis = ms % 1000
        return String(format: "[%02d:%02d.%03d]", minutes, seconds, millis)
    }

    static func parseLyrics(web: [String: Any], timed: [String: Any]?) -> LyricResponse {
        let shelf = first(web["contents"], keys: "musicDescriptionShelfRenderer")
        let plain = label(shelf?["description"])
        let model = first(timed?["contents"], keys: "timedLyricsModel")
            ?? first(web["contents"], keys: "timedLyricsModel")

        let timedLines = rows((model?["lyricsData"] as? [String: Any])?["timedLyricsData"])
        var cues: [(ms: Int, line: String)] = []
        var validTimed = !timedLines.isEmpty
        var previousMS = -1
        for row in timedLines {
            let rawMS = (row["cueRange"] as? [String: Any])?["startTimeMilliseconds"]
            let ms: Int?
            if let n = rawMS as? Int { ms = n }
            else if let s = rawMS as? String { ms = Int(s) }
            else if let n = rawMS as? NSNumber { ms = n.intValue }
            else { ms = nil }
            guard let ms, ms >= 0, ms >= previousMS else { validTimed = false; break }
            previousMS = ms
            let line = replace(
                newlineRegex,
                in: ((row["lyricLine"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                with: " "
            )
            cues.append((ms, line))
        }
        if validTimed && !cues.isEmpty {
            let lrc = cues.map { lrcTimestamp(ms: $0.ms) + $0.line }.joined(separator: "\n")
            return LyricResponse(lrc: .init(lyric: lrc), tlyric: nil, romalrc: nil, yrc: nil,
                                 ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
                                 nolyric: nil, uncollected: nil)
        }
        let text = !plain.isEmpty ? plain : cues.map(\.line).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return LyricResponse(lrc: nil, tlyric: nil, romalrc: nil, yrc: nil,
                                 ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
                                 nolyric: true, uncollected: nil)
        }
        return LyricResponse(lrc: .init(lyric: text), tlyric: nil, romalrc: nil, yrc: nil,
                             ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
                             nolyric: nil, uncollected: nil)
    }

    static func parseCommentCount(_ text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = commentCountRegex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
              let numRange = Range(match.range(at: 1), in: cleaned),
              let base = Double(cleaned[numRange]) else { return nil }
        let suffix = Range(match.range(at: 2), in: cleaned).map { String(cleaned[$0]).uppercased() } ?? ""
        let scale: Double
        switch suffix {
        case "K": scale = 1e3
        case "M": scale = 1e6
        case "B": scale = 1e9
        case "万", "萬": scale = 1e4
        case "亿", "億": scale = 1e8
        default: scale = 1
        }
        return Int((base * scale).rounded())
    }

    private static func parseRelativeDate(_ text: String) -> Date {
        guard let match = relativeDateRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let countRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let value = Double(text[countRange]) else {
            return Date(timeIntervalSince1970: 0)
        }
        let unit = text[unitRange].lowercased()
        let seconds: Double
        if unit.contains("second") || unit.contains("秒") { seconds = 1 }
        else if unit.contains("minute") || unit.contains("分") { seconds = 60 }
        else if unit.contains("hour") || unit.contains("时") || unit.contains("時") { seconds = 3600 }
        else if unit.contains("day") || unit.contains("天") { seconds = 86_400 }
        else if unit.contains("week") || unit.contains("周") || unit.contains("週") { seconds = 604_800 }
        else if unit.contains("month") || unit.contains("月") { seconds = 2_592_000 }
        else { seconds = 31_536_000 }
        return Date(timeIntervalSinceNow: -(value * seconds))
    }

    static func parseCommentThreads(_ data: [String: Any]) -> (comments: [ProviderSongComment], next: String) {
        var entities: [String: [String: Any]] = [:]
        for entity in findAll(data["frameworkUpdates"], keys: ["commentEntityPayload"]) {
            if let id = (entity["properties"] as? [String: Any])?["commentId"] as? String, !id.isEmpty {
                entities[id] = entity
            }
        }
        var comments: [ProviderSongComment] = []
        var next = ""
        for block in findAll(data, keys: ["reloadContinuationItemsCommand", "appendContinuationItemsAction"]) {
            for item in rows(block["continuationItems"]) {
                guard let thread = item["commentThreadRenderer"] as? [String: Any],
                      let cvm = (thread["commentViewModel"] as? [String: Any])?["commentViewModel"] as? [String: Any],
                      let rawID = cvm["commentId"] as? String, !rawID.isEmpty,
                      let entity = entities[rawID],
                      let props = entity["properties"] as? [String: Any],
                      let author = entity["author"] as? [String: Any] else { continue }
                let content = label(props["content"])
                if content.isEmpty { continue }
                let toolbar = entity["toolbar"] as? [String: Any]
                let numericID = abs(PlatformCatalogStore.identifier(provider: .youtubeMusic, kind: "comment", value: rawID))
                comments.append(ProviderSongComment(
                    id: numericID,
                    content: content,
                    nickname: str(author["displayName"]),
                    avatarURL: imageURL(author["avatarThumbnailUrl"]).flatMap(URL.init(string:)),
                    time: parseRelativeDate(str(props["publishedTime"])),
                    likedCount: parseCommentCount(str(toolbar?["likeCountNotliked"])) ?? 0
                ))
            }
            let cursor = token(block)
            if !cursor.isEmpty { next = cursor }
        }
        return (comments, next)
    }
}
