import CryptoKit
import Foundation

/// Pure-native Swift Bilibili platform (zero JavaScriptCore, zero WebKit).
@MainActor
final class BilibiliPlatform: MusicPlatform {
    static let shared = BilibiliPlatform()

    private let sessionStore = BilibiliSessionStore()
    private let client: BilibiliClient
    private var profile: PlatformProfile?
    private var feedRevision = 1
    private var fmPage = 1

    nonisolated let descriptor: PlatformDescriptor

    private var store: PlatformCatalogStore { .shared }
    private var credentials: [String: String] { sessionStore.credentials }

    private init() {
        let sessionStore = self.sessionStore
        self.client = BilibiliClient(sessionStore: sessionStore)
        let endpoints: [MusicServiceFeature: PlatformEndpoint] = [
            .login: .init("/x/passport-login/web/qrcode/generate"),
            .profile: .init("/x/web-interface/nav"),
            .songDetails: .init("/x/web-interface/view"),
            .searchSongs: .init("/x/web-interface/wbi/search/type"),
            .searchArtists: .init("/x/web-interface/wbi/search/type"),
            .searchAlbums: .init("/x/web-interface/wbi/search/type"),
            .searchPlaylists: .init("/x/web-interface/wbi/search/type"),
            .searchSuggestions: .init("https://s.search.bilibili.com/main/suggest"),
            .playback: .init("/x/player/wbi/playurl"),
            .audioQualities: .init("/x/player/wbi/playurl"),
            .userPlaylists: .init("/x/v3/fav/folder/created/list-all"),
            .likedSongs: .init("/x/v3/fav/resource/list"),
            .favoriteChanges: .init("/x/v3/fav/resource/deal"),
            .playlistDetail: .init("/x/v3/fav/resource/list"),
            .playlistCreation: .init("/x/v3/fav/folder/add"),
            .playlistDeletion: .init("/x/v3/fav/folder/del"),
            .playlistTrackAddition: .init("/x/v3/fav/resource/deal"),
            .playlistChanges: .init("/x/v3/fav/folder/edit"),
            .albumDetail: .init("/x/polymer/web-space/seasons_archives_list"),
            .artistDetail: .init("/x/web-interface/card"),
            .artistAlbums: .init("/x/polymer/web-space/seasons_series_list"),
            .toplists: .init("/x/copyright-music-publicity/toplist/music_list"),
            .toplistSongs: .init("/x/copyright-music-publicity/toplist/music_list"),
            .recommendedPlaylists: .init("/x/copyright-music-publicity/toplist/music_list"),
            .recommendedSongs: .init("/x/web-interface/region/feed/rcmd"),
            .dailySongs: .init("/x/copyright-music-publicity/toplist/music_list"),
            .personalFM: .init("/x/web-interface/region/feed/rcmd"),
            .personalizedSuggestions: .init("/x/web-interface/archive/related"),
            .lyrics: .init("/x/player/wbi/v2"),
            .comments: .init("/x/v2/reply"),
            .commentChanges: .init("/x/v2/reply/add")
        ]

        self.descriptor = PlatformDescriptor(
            provider: .bilibili,
            name: "Bilibili",
            shortName: "B站",
            palette: [0xFB7299, 0xFF94B5, 0xCA356C, 0xFFB6CB],
            glyph: BilibiliConstants.glyph,
            endpoints: endpoints,
            dailySongsTitle: String(localized: "热歌榜关联投稿"),
            playlistSectionTitle: String(localized: "收藏夹"),
            renamesPlaylists: true,
            homeModules: [
                .discovery(HomeDiscoverySlot("music")),
                .discovery(HomeDiscoverySlot("hot")),
                .discovery(HomeDiscoverySlot("collections")),
                .similar
            ],
            homeFeed: [
                HomeFeedBlock(slot: HomeDiscoverySlot("music"), title: String(localized: "音乐区推荐"), layout: .songs),
                HomeFeedBlock(slot: HomeDiscoverySlot("hot"), title: String(localized: "热门音乐"), layout: .songs, isOptional: true),
                HomeFeedBlock(slot: HomeDiscoverySlot("collections"), title: String(localized: "榜单与 MV"), layout: .playlists)
            ],
            audioSource: NativePlatformAudioSource(provider: .bilibili),
            homeContinuousMix: .personalFM,
            namesOwnQualityTiers: true,
            commentsNeedLogin: false,
            sessionFingerprint: { sessionStore.fingerprint }
        )
    }

    // MARK: - Session Helpers

    private nonisolated static func computeFingerprint(_ creds: [String: String]) -> String? {
        guard !creds.isEmpty else { return nil }
        let canonical = creds.keys.sorted().map { "\($0)=\(creds[$0] ?? "")" }.joined(separator: "&")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func sanitizedCredentials(_ raw: [String: String], fallbackUserID: String? = nil) throws -> [String: String] {
        var result: [String: String] = [:]
        for key in BilibiliConstants.credentialKeys {
            if let value = raw[key], BilibiliValidators.safeCookie(value) {
                result[key] = value
            }
        }
        guard result["SESSDATA"] != nil, BilibiliValidators.hex32(result["bili_jct"]) else {
            throw BilibiliError.authRequired("未取得完整登录凭证，请重新登录哔哩哔哩")
        }
        let uid = BilibiliValidators.numberID(raw["userid"])
            ?? BilibiliValidators.numberID(result["DedeUserID"])
            ?? BilibiliValidators.numberID(fallbackUserID)
        if let uid {
            if let dede = result["DedeUserID"], dede != uid {
                throw BilibiliError.authRequired("请重新登录哔哩哔哩")
            }
            result["DedeUserID"] = uid
            result["userid"] = uid
        }
        return result
    }

    private func requireUserID() throws -> String {
        let uid = activeUserID
        guard !uid.isEmpty else { throw BilibiliError.authRequired("请先登录哔哩哔哩") }
        return uid
    }

    // MARK: - PlatformSession

    var hasSession: Bool {
        sessionStore.hasCredentials
    }

    func sessionUserID(among saved: [MusicAccount]) -> String {
        let uid = activeUserID
        if !uid.isEmpty { return uid }
        return saved.first(where: { $0.provider == .bilibili })?.userID ?? ""
    }

    var activeUserID: String {
        let creds = credentials
        return creds["userid"] ?? creds["DedeUserID"] ?? profile?.userID ?? ""
    }

    var sessionCredentials: [String: String] { credentials }
    var sessionProfile: PlatformProfile? { profile }

    func restoreSession(_ account: MusicAccount) throws {
        let cleaned = try Self.sanitizedCredentials(account.credentials, fallbackUserID: account.userID)
        sessionStore.update(credentials: cleaned, fingerprint: Self.computeFingerprint(cleaned))
        profile = PlatformProfile(userID: cleaned["userid"] ?? account.userID, nickname: account.nickname, avatarURL: account.avatarURL)
    }

    func adoptRenewedSession(_ renewed: [String: String]) {
        guard hasSession, !renewed.isEmpty, renewed != credentials else { return }
        guard let cleaned = try? Self.sanitizedCredentials(renewed, fallbackUserID: activeUserID) else { return }
        sessionStore.update(credentials: cleaned, fingerprint: Self.computeFingerprint(cleaned))
    }

    func clearSession() throws {
        sessionStore.update(credentials: [:], fingerprint: nil)
        profile = nil
    }

    func clearTransientCache() {
        Task { await client.clearTransientCache() }
    }

    func makeQRLogin() -> PlatformQRLogin? {
        BilibiliQRLogin(client: client)
    }

    func refreshSessionProfile() async -> Bool {
        guard hasSession else { return false }
        guard let inspected = try? await client.inspectAccount(credentials: credentials) else { return false }
        let changed = inspected.profile != profile
        profile = inspected.profile
        return changed
    }

    func identify(credentials input: [String: String], nickname: String, readsProfile: Bool) async throws -> PlatformProfile {
        let cleaned = try Self.sanitizedCredentials(input)
        if readsProfile || cleaned["userid"] == nil {
            let inspected = try await client.inspectAccount(credentials: cleaned)
            return PlatformProfile(
                userID: inspected.profile.userID,
                nickname: inspected.profile.nickname.isEmpty ? nickname : inspected.profile.nickname,
                avatarURL: inspected.profile.avatarURL,
                vipType: inspected.profile.vipType
            )
        }
        guard let uid = cleaned["userid"], !uid.isEmpty else {
            throw BilibiliError.authRequired("登录信息无效")
        }
        return PlatformProfile(userID: uid, nickname: nickname)
    }

    func acceptsImported(_ account: MusicAccount) -> Bool {
        guard !account.credentials.isEmpty, !account.userID.isEmpty,
              let cleaned = try? Self.sanitizedCredentials(account.credentials, fallbackUserID: account.userID) else {
            return false
        }
        return cleaned["userid"] == account.userID
    }

    func validity(of account: MusicAccount) async throws -> MusicAccountValidity {
        guard let cleaned = try? Self.sanitizedCredentials(account.credentials, fallbackUserID: account.userID) else {
            return .invalid
        }
        do {
            _ = try await client.inspectAccount(credentials: cleaned)
            return .valid
        } catch let error as BilibiliError where error.isAuthRequired {
            return .invalid
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unknown
        }
    }

    func membership(of account: MusicAccount) async throws -> (MusicMembership, PlatformProfile?) {
        let cleaned = try Self.sanitizedCredentials(account.credentials, fallbackUserID: account.userID)
        let inspected = try await client.inspectAccount(credentials: cleaned)
        let membership: MusicMembership = inspected.isMember ? .kugouVIP : .none
        return (membership, inspected.profile)
    }
}

// MARK: - PlatformSongCatalog

extension BilibiliPlatform: PlatformSongCatalog {
    func registerReferences(of song: ProviderSong) {
        PluginDataSongCatalog.registerReferences(of: song, provider: .bilibili,
                                                 artistsKey: BilibiliConstants.artistsKey,
                                                 albumKey: BilibiliConstants.albumKey)
    }

    func credits(of song: ProviderSong, names: (artists: [ArtistRef], album: AlbumRef)) -> (artists: [ArtistRef], album: AlbumRef) {
        PluginDataSongCatalog.credits(of: song, provider: .bilibili, names: names,
                                      artistsKey: BilibiliConstants.artistsKey,
                                      albumKey: BilibiliConstants.albumKey)
    }

    func songDetails(ids: [Int]) async throws -> SongDetailPage {
        var songs = try ids.map { try store.song($0) }
        for index in songs.indices where songs[index].name.isEmpty {
            if let (bvid, cid) = try? BilibiliModels.identity(of: songs[index]),
               let row = try? await client.videoView(bvid: bvid),
               let fresh = BilibiliModels.parts(of: row).first(where: { $0.reference.pluginData?["cid"]?.string == cid }) {
                songs[index] = fresh
            }
        }
        return .init(songs: try store.tracks(songs), privileges: nil)
    }
}

// MARK: - PlatformPlaybackResume

extension BilibiliPlatform: PlatformPlaybackResume {
    private func resolveTrackIdentity(_ trackID: Int) -> (bvid: String, cid: Int, aid: Int?)? {
        let song = (try? store.song(trackID)) ?? store.catalog.songs[trackID]
        guard let song, song.source == .bilibili,
              let (bvid, cidStr) = try? BilibiliModels.identity(of: song),
              let cid = Int(cidStr), cid > 0 else { return nil }
        let aid = song.reference.pluginData?["aid"]?.string.flatMap(Int.init)
        return (bvid, cid, aid)
    }

    func remoteResumePosition(for trackID: Int) async -> TimeInterval? {
        guard hasSession, let identity = resolveTrackIdentity(trackID) else { return nil }
        return await client.playerResumeTime(bvid: identity.bvid, cid: identity.cid)
    }

    func reportPlaybackProgress(trackID: Int, position: TimeInterval, duration: TimeInterval, finished: Bool) async {
        guard hasSession, let identity = resolveTrackIdentity(trackID) else { return }
        let clamped = max(0, position.isFinite ? position : 0)
        let seconds = (duration.isFinite && duration > 0)
            ? min(Int(clamped.rounded()), Int(duration.rounded()))
            : Int(clamped.rounded())
        let playedTime = finished ? -1 : seconds
        await client.reportHeartbeat(
            aid: identity.aid,
            bvid: identity.bvid,
            cid: identity.cid,
            playedTime: playedTime,
            realtime: seconds
        )
    }
}

// MARK: - PlatformPlayback & PlatformAudioQualities

extension BilibiliPlatform: PlatformPlayback, PlatformAudioQualities {
    private static let qualityRank: [AudioQuality: Int] = [
        .standard: 1, .higher: 2, .exhigh: 3, .lossless: 4, .hires: 5, .jyeffect: 6, .sky: 7, .jymaster: 8
    ]

    private func pickStream(from streams: [BilibiliAudioStream], requested: AudioQuality) -> BilibiliAudioStream {
        if requested == .sky, let dolby = streams.first(where: { $0.codec == .dolby }) {
            return dolby
        }
        let nonDolby = streams.filter { $0.codec != .dolby }
        let pool = nonDolby.isEmpty ? streams : nonDolby
        // Treat lossless request as eligible for Bilibili's Hi-Res FLAC (30251) since it's the sole lossless tier.
        if requested == .lossless || requested == .hires || requested == .jymaster || requested == .jyeffect {
            if let flac = pool.last(where: { $0.codec == .flac }) { return flac }
        }
        let reqRank = Self.qualityRank[requested] ?? 3
        let eligible = pool.filter { (Self.qualityRank[$0.quality] ?? 0) <= reqRank }
        return eligible.max(by: { (Self.qualityRank[$0.quality] ?? 0) < (Self.qualityRank[$1.quality] ?? 0) })
            ?? pool.first!
    }

    func qualityOptions(for song: ProviderSong, id: Int) async throws -> [AudioQualityOption] {
        let (bvid, cid) = try BilibiliModels.identity(of: song)
        let expectedMS = song.duration > 0 ? Int((song.duration * 1000).rounded()) : nil
        let streams = try await client.dashStreams(bvid: bvid, cid: cid, expectedDurationMS: expectedMS)
        return streams.map { stream in
            var option = AudioQualityOption(quality: stream.quality, title: stream.displayTitle)
            if stream.actual != stream.quality {
                option = option.served(stream.actual, title: stream.displayTitle)
            }
            return option
        }
    }

    func knownQualities(for song: ProviderSong, id: Int) async throws -> [AudioQuality] {
        [.standard, .higher, .exhigh, .hires]
    }

    func preferredSongURL(id: Int, quality: AudioQuality, alwaysHighest: Bool) async throws -> SongURLData? {
        let level = alwaysHighest ? AudioQuality.hires.rawValue : quality.rawValue
        return try await PlatformCatalogStore.shared.songURLs(ids: [id], level: level).first
    }

    func stream(for song: ProviderSong, quality: ProviderAudioQuality, level: String, single: Bool) async throws -> PlatformStream {
        do {
            let (bvid, cid) = try BilibiliModels.identity(of: song)
            let aid = song.reference.pluginData?["aid"]?.string
            let expectedMS = song.duration > 0 ? Int((song.duration * 1000).rounded()) : nil
            let requested = AudioQuality(rawValue: level) ?? AudioQuality(rawValue: quality.rawValue) ?? .exhigh
            let streams = try await client.dashStreams(bvid: bvid, cid: cid, expectedDurationMS: expectedMS)
            let target = pickStream(from: streams, requested: requested)
            let resolved = try await client.resolvePlayableAudio(
                stream: target,
                allStreams: streams,
                bvid: bvid,
                cid: cid,
                aid: aid
            )
            return PlatformStream(
                url: resolved.url,
                durationMS: resolved.durationMS,
                bitrate: resolved.bitrate,
                size: resolved.size,
                format: resolved.format,
                level: resolved.quality.rawValue
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if single {
                throw PlaybackRestriction(reason: error.localizedDescription)
            }
            return PlatformStream(url: nil)
        }
    }
}

// MARK: - PlatformSearching & PlatformSearchKeywords

extension BilibiliPlatform: PlatformSearching, PlatformSearchKeywords {
    private static let favoriteIDRegex = try! NSRegularExpression(
        pattern: #"(?:favlist\?[^#\s]*fid=|^fid[:：])([1-9]\d*)"#,
        options: .caseInsensitive
    )
    private static let directReferenceRegex = try! NSRegularExpression(
        pattern: #"(?:^|\s)(?:BV[\da-z]{10}\b|av[1-9]\d*\b|fid[:：]|(?:https?://)?(?:b23\.tv|bili2233\.cn|(?:www\.|m\.)?bilibili\.com)/)"#,
        options: .caseInsensitive
    )
    private static let shortLinkRegex = try! NSRegularExpression(
        pattern: #"(?:^|\s)(?:https?://)?(b23\.tv|bili2233\.cn)/([\w-]{2,32})(?=[?\s#]|$)"#,
        options: .caseInsensitive
    )
    private static let videoRefRegex = try! NSRegularExpression(
        pattern: #"(?:^|\s)(?:https?://(?:(?:www|m)\.)?bilibili\.com/video/)?(BV[\da-z]{10}|av[1-9]\d{0,17})(?=\b|$)([^\s]*)"#,
        options: .caseInsensitive
    )
    private static let pageParamRegex = try! NSRegularExpression(pattern: #"[?&]p=(\d+)"#)
    private static let allSitePrefixRegex = try! NSRegularExpression(pattern: #"^(?:全站|all)[:：]"#, options: .caseInsensitive)
    private static let sitePrefixStripRegex = try! NSRegularExpression(pattern: #"^(?:音乐|全站|music|all)[:：]\s*"#, options: .caseInsensitive)

    private static func extractFavoriteID(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let m = favoriteIDRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func isDirectReference(_ input: String) -> Bool {
        let ns = input as NSString
        return directReferenceRegex.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private func tryImportVideo(_ input: String) async throws -> (row: JSONValue, songs: [ProviderSong])? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var shortPage: Int? = nil

        let rawNS = raw as NSString
        if let match = Self.shortLinkRegex.firstMatch(in: raw, range: NSRange(location: 0, length: rawNS.length)) {
            let host = rawNS.substring(with: match.range(at: 1)).lowercased()
            let code = rawNS.substring(with: match.range(at: 2))
            shortPage = Self.extractPageParam(raw)
            raw = try await client.resolveShortLink("https://\(host)/\(code)")
        }

        let ns = raw as NSString
        guard let match = Self.videoRefRegex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return nil }

        let token = ns.substring(with: match.range(at: 1))
        let tail = ns.substring(with: match.range(at: 2))
        let pageParam = Self.extractPageParam(tail) ?? shortPage

        let row: JSONValue
        if token.lowercased().hasPrefix("bv") {
            let bvid = "BV" + token.dropFirst(2)
            row = try await client.videoView(bvid: bvid)
        } else {
            let aid = String(token.dropFirst(2))
            row = try await client.videoView(aid: aid)
        }
        let all = BilibiliModels.parts(of: row)
        let items = pageParam.map { p in all.filter { $0.reference.pluginData?["page"]?.int == p } } ?? all
        guard !items.isEmpty else { throw BilibiliError.notFound("未找到该分 P") }
        return (row, items)
    }

    private static func extractPageParam(_ text: String) -> Int? {
        let ns = text as NSString
        guard let m = pageParamRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Int(ns.substring(with: m.range(at: 1)))
    }

    private func resolveVideoRows(
        _ rows: [JSONValue],
        searchMode: Bool = false,
        expand: Bool = false,
        known: Set<String> = []
    ) async throws -> [ProviderSong] {
        guard !rows.isEmpty else { return [] }
        // 1. Batch-hydrate missing CIDs via `article/cards` (chunked by 50) to eliminate N+1 videoView RPCs.
        let needsCards = rows.contains { row in
            BilibiliValidators.bv(row["bvid"]?.string ?? row["bv_id"]?.string) != nil
                && BilibiliValidators.numberID(row["aid"] ?? row["id"]) != nil
                && BilibiliValidators.numberID(row["cid"] ?? row["ugc"]?["first_cid"]) == nil
        }
        let hydratedRows: [JSONValue]
        if needsCards, let cards = try? await client.videoCards(hits: rows) {
            hydratedRows = cards
        } else {
            hydratedRows = rows
        }

        // 2. Partition into synchronously-resolvable single-P tracks vs rows needing full `videoView`.
        var slots: [[ProviderSong]] = Array(repeating: [], count: hydratedRows.count)
        var pendingViews: [(index: Int, bvid: String)] = []
        var missingCIDLookups = 0

        for (index, row) in hydratedRows.enumerated() {
            guard let bvid = BilibiliValidators.bv(row["bvid"]?.string ?? row["bv_id"]?.string) else { continue }
            let cid = BilibiliValidators.numberID(row["cid"] ?? row["ugc"]?["first_cid"])
            let multi = max(row["videos"]?.int ?? 0, row["page"]?.int ?? 0) > 1
            let duration = BilibiliValidators.parseDurationSeconds(row["duration"])

            if cid != nil && !multi && (row["videos"] != nil || row["page"] != nil || duration <= 1200) {
                if let song = BilibiliModels.track(row: row, known: known) {
                    slots[index] = [song]
                }
            } else {
                if searchMode && cid == nil {
                    missingCIDLookups += 1
                    if missingCIDLookups > 2 { continue }
                }
                pendingViews.append((index, bvid))
            }
        }

        // 3. Hydrate remaining multi-P / missing-CID rows with bounded concurrency (max 4).
        if !pendingViews.isEmpty {
            let client = self.client
            let maxConcurrency = 4
            try await withThrowingTaskGroup(of: (Int, [ProviderSong]).self) { group in
                var iterator = pendingViews.makeIterator()
                for _ in 0..<min(maxConcurrency, pendingViews.count) {
                    if let next = iterator.next() {
                        group.addTask {
                            do {
                                let full = try await client.videoView(bvid: next.bvid)
                                let parts = BilibiliModels.parts(of: full)
                                return (next.index, expand ? parts : Array(parts.prefix(1)))
                            } catch let error as BilibiliError where error.isNotFound {
                                return (next.index, [])
                            }
                        }
                    }
                }
                while let (index, songs) = try await group.next() {
                    slots[index] = songs
                    if let next = iterator.next() {
                        group.addTask {
                            do {
                                let full = try await client.videoView(bvid: next.bvid)
                                let parts = BilibiliModels.parts(of: full)
                                return (next.index, expand ? parts : Array(parts.prefix(1)))
                            } catch let error as BilibiliError where error.isNotFound {
                                return (next.index, [])
                            }
                        }
                    }
                }
            }
        }

        var result: [ProviderSong] = []
        result.reserveCapacity(hydratedRows.count)
        var seen = Set<String>()
        for batch in slots {
            for song in batch where seen.insert(song.platformHandle).inserted {
                result.append(song)
            }
        }
        return result
    }

    private func findSearchPage(
        input: String,
        limit: Int,
        offset: Int,
        isArtist: Bool
    ) async throws -> (rows: [JSONValue], total: Int, known: Set<String>) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimNS = trimmed as NSString
        let allSite = Self.allSitePrefixRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimNS.length)) != nil
        let keyword = Self.sitePrefixStripRegex.stringByReplacingMatches(
            in: trimmed,
            range: NSRange(location: 0, length: trimNS.length),
            withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        guard !keyword.isEmpty, limit > 0 else { return ([], 0, []) }
        let pageSize = min(max(limit, 20), 50)
        var page = (max(0, offset) / pageSize) + 1
        var start = max(0, offset) % pageSize
        var collected: [JSONValue] = []
        var total = 0
        var known = Set<String>()

        for _ in 0..<3 where collected.count < limit {
            let data = try await client.searchType(
                keyword: keyword,
                page: page,
                pageSize: pageSize,
                searchType: isArtist ? "bili_user" : "video",
                musicOnly: !allSite
            )
            let hits = Array(BilibiliModels.objectList(data["result"]).prefix(pageSize))
            let enriched = isArtist ? hits : try await client.videoCards(hits: hits)

            if !isArtist {
                for row in enriched {
                    if let key = BilibiliModels.knownCreditKey(row: row) {
                        known.insert(key)
                    }
                }
            }

            if total == 0 {
                total = data["numResults"]?.int ?? enriched.count
            }
            if start < enriched.count {
                let remaining = limit - collected.count
                collected.append(contentsOf: enriched[start..<min(start + remaining, enriched.count)])
            }
            if hits.count < pageSize || offset + collected.count >= total { break }
            start = 0
            page += 1
        }

        return (collected, total, known)
    }

    func search(_ keyword: String, kind: SearchKind, limit: Int, offset: Int) async throws -> SearchPage {
        let ticket = MusicProviderContext.shared.ticket
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else {
            return SearchPage(songs: [], albums: [], artists: [], playlists: [],
                              songCount: 0, albumCount: 0, artistCount: 0, playlistCount: 0)
        }

        await store.prepareCatalog()
        try MusicProviderContext.shared.check(ticket)

        switch kind {
        case .songs:
            if Self.extractFavoriteID(trimmed) != nil {
                return SearchPage(songs: [], albums: nil, artists: nil, playlists: nil,
                                  songCount: 0, albumCount: nil, artistCount: nil, playlistCount: nil)
            }
            if let imported = try await tryImportVideo(trimmed) {
                try MusicProviderContext.shared.check(ticket)
                let slice = Array(imported.songs.dropFirst(offset).prefix(limit))
                let tracks = try store.tracks(slice)
                return SearchPage(songs: tracks, albums: nil, artists: nil, playlists: nil,
                                  songCount: imported.songs.count, albumCount: nil, artistCount: nil, playlistCount: nil)
            }
            let page = try await findSearchPage(input: trimmed, limit: limit, offset: offset, isArtist: false)
            let resolved = try await resolveVideoRows(page.rows, searchMode: true, known: page.known)
            try MusicProviderContext.shared.check(ticket)
            return SearchPage(songs: try store.tracks(resolved), albums: nil, artists: nil, playlists: nil,
                              songCount: page.total, albumCount: nil, artistCount: nil, playlistCount: nil)

        case .artists:
            if Self.isDirectReference(trimmed) {
                return SearchPage(songs: nil, albums: nil, artists: [], playlists: nil,
                                  songCount: nil, albumCount: nil, artistCount: 0, playlistCount: nil)
            }
            let page = try await findSearchPage(input: trimmed, limit: limit, offset: offset, isArtist: true)
            let artists = page.rows.compactMap(BilibiliModels.artist(from:))
            try MusicProviderContext.shared.check(ticket)
            return SearchPage(songs: nil, albums: nil,
                              artists: try store.registerProviderArtists(artists, provider: .bilibili),
                              playlists: nil, songCount: nil, albumCount: nil, artistCount: page.total, playlistCount: nil)

        case .albums:
            let (albums, total) = try await searchCollections(trimmed, limit: limit, offset: offset)
            try MusicProviderContext.shared.check(ticket)
            return SearchPage(songs: nil,
                              albums: try store.registerProviderAlbums(albums, provider: .bilibili),
                              artists: nil, playlists: nil,
                              songCount: nil, albumCount: total, artistCount: nil, playlistCount: nil)

        case .playlists:
            if let fid = Self.extractFavoriteID(trimmed) {
                if offset > 0 {
                    return SearchPage(songs: nil, albums: nil, artists: nil, playlists: [],
                                      songCount: nil, albumCount: nil, artistCount: nil, playlistCount: 1)
                }
                let fav = try await loadFavoriteContents(mediaID: fid)
                try MusicProviderContext.shared.check(ticket)
                let item = BilibiliModels.playlist(
                    handle: "fav:\(fid)",
                    title: BilibiliValidators.cleanText(fav.info["title"]),
                    coverURL: fav.coverURL,
                    trackCount: fav.songs.count,
                    ownerID: BilibiliValidators.numberID(fav.info["mid"]),
                    creatorName: BilibiliValidators.cleanText(fav.info["upper"]?["name"]),
                    isOwned: false,
                    isSubscribed: false
                )
                return SearchPage(songs: nil, albums: nil, artists: nil,
                                  playlists: [try store.playlist(item)],
                                  songCount: nil, albumCount: nil, artistCount: nil, playlistCount: 1)
            }
            let (albums, total) = try await searchCollections(trimmed, limit: limit, offset: offset)
            try MusicProviderContext.shared.check(ticket)
            let playlists = try albums.map { album -> PlaylistSummary in
                let item = BilibiliModels.playlist(
                    handle: album.id,
                    title: album.name,
                    coverURL: album.coverURL,
                    trackCount: album.trackCount ?? 0,
                    creatorName: album.artistName,
                    isOwned: false
                )
                return try store.playlist(item)
            }
            return SearchPage(songs: nil, albums: nil, artists: nil, playlists: playlists,
                              songCount: nil, albumCount: nil, artistCount: nil, playlistCount: total)
        }
    }

    private func searchCollections(_ trimmed: String, limit: Int, offset: Int) async throws -> ([ProviderAlbum], Int) {
        if Self.extractFavoriteID(trimmed) != nil { return ([], 0) }
        if let imported = try await tryImportVideo(trimmed) {
            let items = BilibiliModels.collections(from: imported.row)
            return (Array(items.dropFirst(offset).prefix(limit)), items.count)
        }
        let page = try await findSearchPage(input: trimmed, limit: limit, offset: offset, isArtist: false)
        var seen = Set<String>()
        var seenSeasons = Set<String>()
        var albums: [ProviderAlbum] = []
        for row in page.rows {
            var groups: [ProviderAlbum] = []
            if let seasonID = BilibiliValidators.numberID(row["season_id"]),
               seenSeasons.insert(seasonID).inserted,
               let bvid = BilibiliValidators.bv(row["bvid"]?.string),
               let full = try? await client.videoView(bvid: bvid) {
                groups = BilibiliModels.collections(from: full)
            } else {
                groups = BilibiliModels.collections(from: row)
            }
            for album in groups where seen.insert(album.id).inserted {
                albums.append(album)
            }
        }
        return (Array(albums.prefix(limit)), page.total)
    }

    func searchKeywords(for keyword: String, limit: Int) async throws -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0, !Self.isDirectReference(trimmed), Self.extractFavoriteID(trimmed) == nil else {
            return []
        }
        let suggestions = try await client.searchSuggestions(term: trimmed)
        return SearchKeywords.unique(suggestions, excluding: trimmed, limit: limit)
    }
}

// MARK: - Library, Favorites & Playlist Editing

extension BilibiliPlatform: PlatformLibrary, PlatformLikedSongs, PlatformPlaylistReading,
                            PlatformPlaylistEditing, PlatformFavorites, PlatformPlaylistCovers {

    private func ownFavoriteFolders() async throws -> [JSONValue] {
        let uid = try requireUserID()
        let data = try await client.get(
            "v3/fav/folder/created/list-all",
            params: ["up_mid": uid],
            stage: .favorites,
            ttl: 30,
            group: "fav"
        )
        return BilibiliModels.objectList(data["list"]).filter {
            BilibiliValidators.numberID($0["id"]) != nil && $0["mid"]?.string == uid
        }
    }

    private func collectedFavoriteFolders(uid: String) async throws -> [JSONValue] {
        var rows: [JSONValue] = []
        for page in 1...50 {
            let data = try await client.get(
                "v3/fav/folder/collected/list",
                params: ["up_mid": uid, "pn": String(page), "ps": "20", "platform": "web"],
                stage: .favorites,
                ttl: 30,
                group: "fav"
            )
            let batch = BilibiliModels.objectList(data["list"]).filter { BilibiliValidators.numberID($0["id"]) != nil }
            rows.append(contentsOf: batch)
            let hasMore = data["has_more"]?.bool == true || data["has_more"]?.int == 1
            if !hasMore || batch.isEmpty { break }
        }
        return rows
    }

    private func favoriteCover(info: JSONValue, medias: [JSONValue]) -> URL? {
        if let custom = BilibiliValidators.normalizeImageURL(info["cover"]) { return custom }
        for row in medias where Self.isAvailableFavoriteMedia(row) {
            if let cover = BilibiliValidators.normalizeImageURL(row["cover"] ?? row["pic"]) { return cover }
        }
        return nil
    }

    private static func isAvailableFavoriteMedia(_ row: JSONValue) -> Bool {
        let attr = row["attr"]?.int ?? 0
        let type = row["type"]?.int ?? 0
        return attr == 0 && (type == 2 || type == 12)
    }

    private func favoritePage(mediaID: String, page: Int = 1) async throws -> (info: JSONValue, medias: [JSONValue], hasMore: Bool, missingCount: Int) {
        guard let validID = BilibiliValidators.numberID(mediaID) else {
            throw BilibiliError.notFound("收藏夹编号无效")
        }
        let data = try await client.get(
            "v3/fav/resource/list",
            params: ["media_id": validID, "pn": String(page), "ps": "20", "platform": "web"],
            stage: .favorites,
            ttl: 30,
            group: "fav"
        )
        let info = data["info"] ?? .object([:])
        guard let infoID = BilibiliValidators.numberID(info["id"]), infoID == validID else {
            throw BilibiliError.notFound("收藏夹不存在或无权访问")
        }
        let medias = BilibiliModels.objectList(data["medias"])
        let hasMore = data["has_more"]?.bool == true || data["has_more"]?.int == 1
        let mediaCount = info["media_count"]?.int ?? 0
        let missingCount = (medias.isEmpty && page == 1 && mediaCount > 0) ? mediaCount : 0
        return (info, medias, hasMore, missingCount)
    }

    /// Loads all videos and expands all multi-P parts via `/x/v2/medialist/resource/list` in batches of 100.
    private func fetchMediaListSongs(mediaID: String) async throws -> [ProviderSong]? {
        var songs: [ProviderSong] = []
        var seen = Set<String>()
        var cursors = Set<String>()
        var oid = "0"
        var otype = 2

        for _ in 0..<100 {
            let data = try await client.get(
                "v2/medialist/resource/list",
                params: [
                    "type": "3",
                    "biz_id": mediaID,
                    "ps": "100",
                    "oid": oid,
                    "otype": String(otype),
                    "with_current": "false",
                    "direction": "false",
                    "desc": "true",
                    "sort_field": "1"
                ],
                stage: .favorites,
                ttl: 0,
                group: "fav"
            )
            let rows = BilibiliModels.objectList(data["media_list"])
            for row in rows {
                let type = row["type"]?.int ?? 0
                guard type == 2 || type == 12,
                      let bvid = BilibiliValidators.bv(row["bv_id"]?.string ?? row["bvid"]?.string) else { continue }
                let pages = BilibiliModels.objectList(row["pages"])
                guard !pages.isEmpty else { continue }
                var videoObj = row.object ?? [:]
                videoObj["bvid"] = .string(bvid)
                videoObj["videos"] = .number(Double(pages.count))
                if videoObj["desc"] == nil, let intro = videoObj["intro"] { videoObj["desc"] = intro }
                let videoVal = JSONValue.object(videoObj)

                for part in pages {
                    guard let cid = BilibiliValidators.numberID(part["id"]) else { continue }
                    var partObj = part.object ?? [:]
                    partObj["cid"] = .string(cid)
                    if partObj["part"] == nil, let t = partObj["title"] { partObj["part"] = t }
                    if let song = BilibiliModels.track(row: videoVal, part: .object(partObj)),
                       seen.insert(song.platformHandle).inserted {
                        songs.append(song)
                    }
                }
            }
            if data["has_more"]?.bool != true { break }
            guard let last = rows.last,
                  let nextOID = BilibiliValidators.numberID(last["id"]),
                  let nextType = last["type"]?.int else { break }
            let cursor = "\(nextType):\(nextOID)"
            guard cursors.insert(cursor).inserted else { break }
            oid = nextOID
            otype = nextType
        }
        return songs.isEmpty ? nil : songs
    }

    private func loadFavoriteContents(mediaID: String) async throws -> (info: JSONValue, coverURL: URL?, songs: [ProviderSong]) {
        let first = try await favoritePage(mediaID: mediaID, page: 1)
        var availableRows = first.medias.filter(Self.isAvailableFavoriteMedia)

        var resolvedSongs: [ProviderSong]? = nil
        let multiCount = availableRows.filter { ($0["page"]?.int ?? 1) > 1 }.count
        if first.missingCount > 0 || first.hasMore || multiCount > 1 {
            resolvedSongs = try? await fetchMediaListSongs(mediaID: mediaID)
        }

        if resolvedSongs == nil {
            var hasMore = first.hasMore
            var pn = 2
            while hasMore && pn <= 100 {
                let next = try await favoritePage(mediaID: mediaID, page: pn)
                availableRows.append(contentsOf: next.medias.filter(Self.isAvailableFavoriteMedia))
                hasMore = next.hasMore
                pn += 1
            }
            resolvedSongs = try await resolveVideoRows(availableRows, expand: true)
        }

        let items = resolvedSongs ?? []
        let cover = favoriteCover(info: first.info, medias: first.medias) ?? items.compactMap(\.coverURL).first
        return (first.info, cover, items)
    }

    private func collectedFavoriteFoldersOptional(uid: String) async -> [JSONValue] {
        (try? await collectedFavoriteFolders(uid: uid)) ?? []
    }

    func userPlaylists() async throws -> [PlaylistSummary] {
        let ticket = MusicProviderContext.shared.ticket
        let uid = try requireUserID()
        async let createdTask = ownFavoriteFolders()
        async let savedTask = collectedFavoriteFoldersOptional(uid: uid)
        let (created, saved) = (try await createdTask, await savedTask)

        // list-all often omits custom covers; hydrate from paginated created/list.
        var coverByID: [String: URL] = [:]
        let needsCovers = created.contains { ($0["media_count"]?.int ?? 0) > 0 && BilibiliValidators.normalizeImageURL($0["cover"]) == nil }
        if needsCovers {
            for pn in 1...10 {
                guard let page = try? await client.get(
                    "v3/fav/folder/created/list",
                    params: ["up_mid": uid, "pn": String(pn), "ps": "20", "platform": "web"],
                    stage: .favorites,
                    ttl: 30,
                    group: "fav"
                ) else { break }
                for row in BilibiliModels.objectList(page["list"]) {
                    if row["mid"]?.string == uid,
                       let id = BilibiliValidators.numberID(row["id"]),
                       let cover = BilibiliValidators.normalizeImageURL(row["cover"]) {
                        coverByID[id] = cover
                    }
                }
                if page["has_more"]?.bool != true && page["has_more"]?.int != 1 { break }
            }
        }

        await store.prepareCatalog()
        try MusicProviderContext.shared.check(ticket)

        var playlists: [ProviderPlaylist] = []
        for row in created {
            guard var folder = BilibiliModels.folder(from: row, owned: true) else { continue }
            if folder.coverURL == nil, let id = BilibiliValidators.numberID(row["id"]) {
                folder.coverURL = coverByID[id]
            }
            playlists.append(folder)
        }
        for row in saved {
            guard let folder = BilibiliModels.folder(from: row, owned: false) else { continue }
            playlists.append(folder)
        }

        return try playlists.map { item in
            let liked = item.reference.pluginData?[BilibiliConstants.likedKey]?.bool == true
            return try store.playlist(item, owned: item.isOwned ?? false, liked: liked)
        }
    }

    func likedSongs() async throws -> [Track] {
        let created = try await ownFavoriteFolders()
        guard let defaultRow = created.first(where: { row in
            guard let attr = row["attr"]?.int else { return false }
            return (attr & 2) == 0
        }), let mediaID = BilibiliValidators.numberID(defaultRow["id"]) else {
            return []
        }
        let contents = try await loadFavoriteContents(mediaID: mediaID)
        return try store.tracks(contents.songs)
    }

    func likedSongs(among playlists: [PlaylistSummary]) async throws -> [Track] {
        try await likedSongs()
    }

    func playlistCover(id: Int) async throws -> String? {
        let item = try store.catalogPlaylist(id)
        if let cover = item.coverURL?.absoluteString, !cover.isEmpty { return cover }
        let handle = BilibiliModels.playlistHandle(of: item)
        if handle.hasPrefix("fav:") {
            let page = try await favoritePage(mediaID: String(handle.dropFirst(4)))
            return favoriteCover(info: page.info, medias: page.medias)?.absoluteString
        }
        let detail = try await loadPlaylist(item, id: id)
        return detail.playlist.coverURL?.absoluteString ?? detail.songs.compactMap(\.coverURL).first?.absoluteString
    }

    func loadPlaylist(_ item: ProviderPlaylist, id: Int) async throws -> PlatformPlaylistContent {
        let handle = BilibiliModels.playlistHandle(of: item)

        if handle.hasPrefix("chart:") {
            let songs = try await loadChartSongs(chartID: handle)
            var updated = item
            if updated.coverURL == nil { updated.coverURL = songs.compactMap(\.coverURL).first }
            return PlatformPlaylistContent(playlist: updated, songs: songs, isOwned: false, isLiked: false, isChart: true)
        }

        if handle.hasPrefix("fav:") {
            let mediaID = String(handle.dropFirst(4))
            let fav = try await loadFavoriteContents(mediaID: mediaID)
            let owned = hasSession && fav.info["mid"]?.string == activeUserID
            var updated = BilibiliModels.folder(from: fav.info, owned: owned) ?? item
            updated.coverURL = fav.coverURL ?? item.coverURL
            let subscribed = !owned && ((fav.info["fav_state"]?.int ?? 0) != 0 || AccountStore.shared.isSubscribed(playlistID: id))
            updated.isOwned = owned
            updated.isSubscribed = subscribed
            let isLiked = updated.reference.pluginData?[BilibiliConstants.likedKey]?.bool == true
            return PlatformPlaylistContent(
                playlist: updated,
                songs: fav.songs,
                isOwned: owned,
                isLiked: isLiked,
                isChart: false,
                description: BilibiliValidators.cleanText(fav.info["intro"])
            )
        }

        // Collection (parts:, season:, series:)
        let album = ProviderAlbum(id: handle, name: item.name, artistName: item.creatorName, coverURL: item.coverURL, source: .bilibili)
        let collection = try await loadCollection(album)
        var updated = item
        if !collection.album.name.isEmpty { updated.name = collection.album.name }
        if let cover = collection.album.coverURL { updated.coverURL = cover }
        updated.isOwned = false
        return PlatformPlaylistContent(
            playlist: updated,
            songs: collection.songs,
            isOwned: false,
            isLiked: false,
            isChart: false,
            description: collection.description
        )
    }

    private func aid(of song: ProviderSong) async throws -> String {
        let (bvid, cid) = try BilibiliModels.identity(of: song)
        if let cached = BilibiliValidators.numberID(song.reference.pluginData?["aid"]?.string) {
            return cached
        }
        let row = try await client.videoView(bvid: bvid)
        guard BilibiliModels.parts(of: row).contains(where: { $0.reference.pluginData?["cid"]?.string == cid }),
              let aid = BilibiliValidators.numberID(row["aid"]) else {
            throw BilibiliError.notFound("分 P 已失效")
        }
        return aid
    }

    private func findOwnedFolder(id playlistID: Int?) async throws -> JSONValue {
        let folders = try await ownFavoriteFolders()
        if let playlistID {
            let item = try store.catalogPlaylist(playlistID)
            let handle = BilibiliModels.playlistHandle(of: item)
            guard let row = folders.first(where: { "fav:\($0["id"]?.string ?? "")" == handle }) else {
                throw BilibiliError.notFound("未找到当前账号的收藏夹")
            }
            return row
        }
        guard let row = folders.first(where: { (($0["attr"]?.int ?? 2) & 2) == 0 }) else {
            throw BilibiliError.notFound("未找到当前账号的默认收藏夹")
        }
        return row
    }

    private func mutateFavoriteFolder(folderRow: JSONValue, songs: [ProviderSong], adding: Bool) async throws {
        guard let mediaID = BilibiliValidators.numberID(folderRow["id"]) else {
            throw BilibiliError.notFound("收藏夹编号无效")
        }
        var seenAIDs = Set<String>()
        for song in songs {
            let rid = try await aid(of: song)
            guard seenAIDs.insert(rid).inserted else { continue }
            _ = try await client.post("v3/fav/resource/deal", form: [
                "rid": rid,
                "type": "2",
                "add_media_ids": adding ? mediaID : "",
                "del_media_ids": adding ? "" : mediaID
            ], stage: .favorites)
        }
        await client.invalidate(group: "fav")
    }

    func setLiked(_ song: ProviderSong, liked: Bool) async throws {
        let defaultFolder = try await findOwnedFolder(id: nil)
        try await mutateFavoriteFolder(folderRow: defaultFolder, songs: [song], adding: liked)
    }

    func createPlaylist(name: String, isPrivate: Bool) async throws -> Int {
        let result = try await client.post("v3/fav/folder/add", form: [
            "title": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "privacy": isPrivate ? "1" : "0",
            "intro": ""
        ], stage: .favorites)
        await client.invalidate(group: "fav")
        guard let folder = BilibiliModels.folder(from: result, owned: true) else {
            throw BilibiliError.invalidResponse("未收到收藏夹编号，请刷新列表")
        }
        let summary = try store.playlist(folder, owned: true, liked: false)
        SidebarResources.libraryChanged()
        return summary.id
    }

    func deletePlaylist(id: Int) async throws {
        let row = try await findOwnedFolder(id: id)
        guard let attr = row["attr"]?.int, (attr & 2) != 0,
              let mediaID = BilibiliValidators.numberID(row["id"]) else {
            throw BilibiliError.unsupported("不能删除默认收藏夹")
        }
        _ = try await client.post("v3/fav/folder/del", form: ["media_ids": mediaID], stage: .favorites)
        await client.invalidate(group: "fav")
        SidebarResources.libraryChanged()
    }

    func renamePlaylist(id: Int, name: String) async throws -> String {
        let row = try await findOwnedFolder(id: id)
        guard let attr = row["attr"]?.int, (attr & 2) != 0,
              let mediaID = BilibiliValidators.numberID(row["id"]) else {
            throw BilibiliError.unsupported("默认收藏夹不能改名")
        }
        let page = try await favoritePage(mediaID: mediaID)
        let privacy = String((page.info["attr"]?.int ?? attr) & 1)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = try await client.post("v3/fav/folder/edit", form: [
            "media_id": mediaID,
            "title": trimmed,
            "intro": page.info["intro"]?.string ?? "",
            "cover": page.info["cover"]?.string ?? "",
            "privacy": privacy
        ], stage: .favorites)
        await client.invalidate(group: "fav")
        SidebarResources.libraryChanged()
        let title = BilibiliValidators.cleanText(saved["title"])
        let finalTitle = title.isEmpty ? trimmed : title
        store.catalog.playlists[id]?.name = finalTitle
        store.persist()
        return finalTitle
    }

    func updatePlaylistTracks(id: Int, trackIDs: [Int], adding: Bool) async throws {
        let folder = try await findOwnedFolder(id: id)
        let songs = try trackIDs.map { try store.song($0) }
        try await mutateFavoriteFolder(folderRow: folder, songs: songs, adding: adding)
        SidebarResources.libraryChanged()
    }
}

// MARK: - Albums & Artists

extension BilibiliPlatform: PlatformAlbumReading, PlatformArtistReading, PlatformArtistTracks, PlatformArtistAlbums {
    private func loadCollection(_ album: ProviderAlbum) async throws -> (album: ProviderAlbum, songs: [ProviderSong], description: String) {
        let components = album.id.split(separator: ":").map(String.init)
        guard components.count >= 2 else { throw BilibiliError.notFound("无效的合集或系列") }
        let kind = components[0]

        if kind == "parts", let bvid = BilibiliValidators.bv(components[1]) {
            let row = try await client.videoView(bvid: bvid)
            let parts = BilibiliModels.parts(of: row)
            var seen = Set<String>()
            let unique = parts.filter { seen.insert($0.platformHandle).inserted }
            let meta = BilibiliModels.collections(from: row).first(where: { $0.id == album.id }) ?? album
            return (meta, unique, BilibiliValidators.cleanText(row["desc"]))
        }

        guard components.count == 3, (kind == "season" || kind == "series"),
              let mid = BilibiliValidators.numberID(components[1]),
              let sid = BilibiliValidators.numberID(components[2]) else {
            throw BilibiliError.notFound("无效的合集或系列")
        }

        let isSeason = kind == "season"
        var rows: [JSONValue] = []
        var detail = album
        var description = ""

        for p in 1...50 {
            let page: JSONValue
            if isSeason {
                page = try await client.get(
                    "polymer/web-space/seasons_archives_list",
                    params: ["mid": mid, "season_id": sid, "page_num": String(p), "page_size": "30", "sort_reverse": "false"],
                    sign: true,
                    stage: .albums
                )
            } else {
                page = try await client.get(
                    "series/archives",
                    params: ["mid": mid, "series_id": sid, "pn": String(p), "ps": "30", "only_normal": "true", "sort": "asc"],
                    sign: true,
                    stage: .albums
                )
            }
            let items = BilibiliModels.objectList(page["archives"])
            if items.isEmpty { break }

            if p == 1 && isSeason {
                if let meta = page["meta"], let parsed = BilibiliModels.collection(meta: meta, kind: "season", mid: mid) {
                    detail = parsed
                    description = BilibiliValidators.cleanText(meta["description"])
                }
                if let firstBV = BilibiliValidators.bv(items[0]["bvid"]?.string),
                   let full = try? await client.videoView(bvid: firstBV),
                   full["ugc_season"]?["id"]?.string == sid,
                   let episodes = BilibiliModels.seasonEpisodes(group: full["ugc_season"]!, expectedTotal: page["page"]?["total"]?.int) {
                    let owner = full["owner"]
                    let songs = episodes.compactMap { ep -> ProviderSong? in
                        var rowObj = ep["arc"]?.object ?? [:]
                        if rowObj["owner"] == nil, let author = ep["arc"]?["author"] ?? owner { rowObj["owner"] = author }
                        rowObj["bvid"] = ep["bvid"]
                        rowObj["cid"] = ep["cid"]
                        rowObj["aid"] = ep["aid"]
                        if let t = ep["title"]?.string, !t.isEmpty { rowObj["title"] = .string(t) }
                        if let epPages = ep["pages"] { rowObj["pages"] = epPages }
                        let parts = BilibiliModels.parts(of: .object(rowObj))
                        return parts.first(where: { $0.reference.pluginData?["cid"]?.string == ep["cid"]?.string }) ?? parts.first
                    }
                    return (detail, songs, description)
                }
            }

            rows.append(contentsOf: items)
            let total = page["page"]?["total"]?.int ?? page["meta"]?["total"]?.int ?? Int.max
            if rows.count >= total || items.count < 30 { break }
        }

        let songs = try await resolveVideoRows(rows)
        return (detail, songs, description)
    }

    func album(id: Int) async throws -> AlbumDetailResponse {
        let item = try store.catalogAlbum(id, on: .bilibili)
        let loaded = try await loadCollection(item)
        let tracks = try store.tracks(loaded.songs)
        let merged = ProviderAlbum(
            id: loaded.album.id,
            name: loaded.album.name.isEmpty ? item.name : loaded.album.name,
            artistName: loaded.album.artistName.isEmpty ? item.artistName : loaded.album.artistName,
            coverURL: loaded.album.coverURL ?? item.coverURL,
            source: .bilibili,
            trackCount: tracks.count,
            releaseType: loaded.album.releaseType ?? item.releaseType,
            releaseDateMS: loaded.album.releaseDateMS ?? item.releaseDateMS
        )
        if store.catalog.albums[id] != merged {
            store.catalog.albums[id] = merged
            store.persist()
        }
        let artistName = merged.artistName.isEmpty ? (tracks.first?.artistNames ?? "") : merged.artistName
        let artistID = tracks.first?.artists.first?.id ?? 0
        let detail = AlbumDetail(
            id: id,
            name: merged.name,
            picUrl: merged.coverURL?.absoluteString ?? tracks.first?.album.picUrl ?? "",
            artist: ArtistSummary(id: artistID, name: artistName, picUrl: nil),
            publishTime: merged.releaseDateMS ?? 0,
            description: loaded.description,
            company: "",
            size: tracks.count,
            subType: merged.releaseType ?? ""
        )
        return AlbumDetailResponse(album: detail, songs: tracks)
    }

    func artist(id: Int) async throws -> ArtistPage {
        let item = try store.catalogArtist(id, on: .bilibili)
        guard let mid = BilibiliValidators.numberID(item.id) else {
            throw BilibiliError.notFound("请在歌手搜索中选择 UP 主")
        }
        async let cardTask = client.get("web-interface/card", params: ["mid": mid], stage: .artist)
        async let tracksTask = artistTracks(id: id, limit: 12, offset: 0)
        let (response, (_, hotTracks, _)) = try await (cardTask, tracksTask)
        let card = response["card"] ?? .object([:])
        let name = BilibiliValidators.cleanText(card["name"]).isEmpty ? item.name : BilibiliValidators.cleanText(card["name"])
        let cover = BilibiliValidators.normalizeImageURL(card["face"]) ?? item.coverURL
        let desc = BilibiliValidators.cleanText(card["sign"])
        let videoCount = response["archive_count"]?.int ?? card["videos"]?.int ?? 0

        let freshArtist = ProviderArtist(id: mid, name: name, coverURL: cover, source: .bilibili)
        if store.catalog.artists[id] != freshArtist {
            store.catalog.artists[id] = freshArtist
            store.persist()
        }

        let summary = ArtistSummary(
            id: id,
            name: name,
            picUrl: cover?.absoluteString,
            albumSize: 0,
            musicSize: videoCount,
            briefDesc: desc
        )
        return ArtistPage(artist: summary, hotSongs: hotTracks)
    }

    func artistTracks(id: Int, limit: Int, offset: Int) async throws -> (name: String, tracks: [Track], hasMore: Bool) {
        let item = try store.catalogArtist(id, on: .bilibili)
        guard let mid = BilibiliValidators.numberID(item.id) else {
            throw BilibiliError.notFound("请在歌手搜索中选择 UP 主")
        }
        let page = 1 + (offset / 30)
        let start = offset % 30
        let data = try await client.get(
            "space/wbi/arc/search",
            params: ["mid": mid, "pn": String(page), "ps": "30", "order": "pubdate"],
            sign: true,
            stage: .artist
        )
        let vlist = BilibiliModels.objectList(data["list"]?["vlist"])
        let sliced = start < vlist.count ? Array(vlist[start..<min(start + limit, vlist.count)]) : []
        let resolved = try await resolveVideoRows(sliced)
        let tracks = try store.tracks(resolved)
        let total = data["page"]?["count"]?.int ?? 0
        let authorName = BilibiliValidators.cleanText(sliced.first?["author"])
        return (authorName.isEmpty ? item.name : authorName, tracks, !sliced.isEmpty && (offset + sliced.count < total))
    }

    func artistAlbums(_ artist: ProviderArtist, limit: Int, offset: Int) async throws -> (albums: [ProviderAlbum], hasMore: Bool) {
        guard let mid = BilibiliValidators.numberID(artist.id) else {
            throw BilibiliError.notFound("请在歌手搜索中选择 UP 主")
        }
        guard limit > 0 else { return ([], false) }
        let pageSize = min(max(limit, 20), 50)
        var page = 1 + (max(0, offset) / pageSize)
        var start = max(0, offset) % pageSize
        var collected: [ProviderAlbum] = []
        var seen = Set<String>()
        var total = 0

        for _ in 0..<3 where collected.count < limit {
            let data = try await client.get(
                "polymer/web-space/seasons_series_list",
                params: ["mid": mid, "page_num": String(page), "page_size": String(pageSize)],
                sign: true,
                stage: .albums
            )
            let groups = data["items_lists"] ?? .object([:])
            let seasons = BilibiliModels.objectList(groups["seasons_list"]).compactMap {
                BilibiliModels.collection(meta: $0["meta"] ?? $0, kind: "season", mid: mid)
            }
            let series = BilibiliModels.objectList(groups["series_list"]).compactMap {
                BilibiliModels.collection(meta: $0["meta"] ?? $0, kind: "series", mid: mid)
            }
            let combined = seasons + series
            if total == 0 {
                total = groups["page"]?["total"]?.int ?? combined.count
            }
            if start < combined.count {
                for album in combined[start...] where seen.insert(album.id).inserted {
                    collected.append(album)
                    if collected.count >= limit { break }
                }
            }
            if combined.count < pageSize || offset + collected.count >= total { break }
            start = 0
            page += 1
        }
        return (collected, !collected.isEmpty && (offset + collected.count < total))
    }
}

// MARK: - Discovery, Charts, Home & Explore

extension BilibiliPlatform: PlatformToplists, PlatformRecommendedPlaylists, PlatformRecommendedSongs,
                            PlatformDailySongs, PlatformPersonalFM, PlatformSimilarSongs,
                            PlatformHomeFeed, PlatformExplore {

    private static let chartDefinitions: [(id: String, title: String, kind: String)] = [
        ("chart:hot", "哔哩哔哩热歌榜 · 关联投稿", "chart"),
        ("chart:mv", "热歌 MV · 音频", "chart"),
        ("chart:music", "音乐区推荐", "playlist")
    ]

    private func fetchPopularHits() async throws -> [JSONValue] {
        let periodsData = try await client.get(
            "copyright-music-publicity/toplist/all_period",
            params: ["list_type": "1"],
            stage: .charts,
            ttl: 1800
        )
        let allPeriods: [JSONValue] = (periodsData["list"]?.object?.values.flatMap { BilibiliModels.objectList($0) }) ?? []
        let latest = allPeriods.sorted { ($0["publish_time"]?.double ?? 0) > ($1["publish_time"]?.double ?? 0) }.first
        guard let periodID = BilibiliValidators.numberID(latest?["ID"]) else {
            throw BilibiliError.invalidResponse("暂无热歌榜")
        }
        let hitsData = try await client.get(
            "copyright-music-publicity/toplist/music_list",
            params: ["list_id": periodID],
            stage: .charts,
            ttl: 1800
        )
        return BilibiliModels.objectList(hitsData["list"]).sorted { ($0["rank"]?.int ?? Int.max) < ($1["rank"]?.int ?? Int.max) }
    }

    private func fetchMusicFeedArchives(displayID: Int) async throws -> [JSONValue] {
        let data = try await client.get(
            "web-interface/region/feed/rcmd",
            params: [
                "from_region": "1003",
                "display_id": String(displayID),
                "request_cnt": "20",
                "device": "web",
                "plat": "30"
            ],
            stage: .recommendations,
            ttl: 60,
            group: "feed"
        )
        return BilibiliModels.objectList(data["archives"]).filter { BilibiliValidators.bv($0["bvid"]?.string) != nil }
    }

    private func loadChartSongs(chartID: String, prefetchedHits: [JSONValue]? = nil) async throws -> [ProviderSong] {
        switch chartID {
        case "chart:music":
            return try await resolveVideoRows(try await fetchMusicFeedArchives(displayID: feedRevision))
        case "chart:mv":
            let hits: [JSONValue]
            if let prefetchedHits {
                hits = prefetchedHits
            } else {
                hits = try await fetchPopularHits()
            }
            let mvRows: [JSONValue] = hits.compactMap { h in
                guard let bvid = BilibiliValidators.bv(h["mv_bvid"]?.string) else { return nil }
                return .object([
                    "bvid": .string(bvid),
                    "aid": h["mv_aid"] ?? .null,
                    "cover": h["mv_cover"] ?? .null
                ])
            }
            let cards = try await client.videoCards(hits: mvRows)
            return try await resolveVideoRows(cards)
        case "chart:hot":
            let hits: [JSONValue]
            if let prefetchedHits {
                hits = prefetchedHits
            } else {
                hits = try await fetchPopularHits()
            }
            var seen = Set<String>()
            var songs: [ProviderSong] = []
            for h in hits {
                guard let bvid = BilibiliValidators.bv(h["creation_bvid"]?.string),
                      let cid = BilibiliValidators.numberID(h["creation_first_cid"]) else { continue }
                let row: JSONValue = .object([
                    "bvid": .string(bvid),
                    "cid": .string(cid),
                    "title": h["creation_title"] ?? .null,
                    "aid": h["creation_aid"] ?? .null,
                    "duration": h["creation_duration"] ?? .null,
                    "cover": h["creation_cover"] ?? .null,
                    "mid": h["creation_up"] ?? .null,
                    "author": h["creation_nickname"] ?? .null
                ])
                if let song = BilibiliModels.track(row: row), seen.insert(song.platformHandle).inserted {
                    songs.append(song)
                }
            }
            return songs
        default:
            throw BilibiliError.notFound("榜单不存在")
        }
    }

    private func fetchPopularHitsResult() async -> Result<[JSONValue], Error> {
        do { return .success(try await fetchPopularHits()) }
        catch { return .failure(error) }
    }

    private func loadChartSongsResult(chartID: String, prefetchedHits: [JSONValue]? = nil) async -> Result<[ProviderSong], Error> {
        do { return .success(try await loadChartSongs(chartID: chartID, prefetchedHits: prefetchedHits)) }
        catch { return .failure(error) }
    }

    private func optionalChartSongsResult(include: Bool, chartID: String) async -> Result<[ProviderSong], Error>? {
        guard include else { return nil }
        return await loadChartSongsResult(chartID: chartID)
    }

    private func buildOverview(onlyCharts: Bool = false) async throws -> (playlists: [ProviderPlaylist], hot: [ProviderSong], music: [ProviderSong]) {
        let defs = onlyCharts ? Self.chartDefinitions.filter { $0.kind == "chart" } : Self.chartDefinitions
        let includeMusic = defs.contains { $0.id == "chart:music" }

        // Fetch popular hits (shared by chart:hot & chart:mv) and music feed concurrently.
        async let popularTask = fetchPopularHitsResult()
        async let musicTask = optionalChartSongsResult(include: includeMusic, chartID: "chart:music")

        let popularResult = await popularTask
        var songsByID: [String: [ProviderSong]] = [:]
        var firstError: Error?

        switch popularResult {
        case .success(let hits):
            async let hotSongsTask = loadChartSongsResult(chartID: "chart:hot", prefetchedHits: hits)
            async let mvSongsTask = loadChartSongsResult(chartID: "chart:mv", prefetchedHits: hits)
            let (hotRes, mvRes) = await (hotSongsTask, mvSongsTask)
            switch hotRes {
            case .success(let list): songsByID["chart:hot"] = list
            case .failure(let err): if firstError == nil { firstError = err }
            }
            switch mvRes {
            case .success(let list): songsByID["chart:mv"] = list
            case .failure(let err): if firstError == nil { firstError = err }
            }
        case .failure(let err):
            firstError = err
        }

        if let musicRes = await musicTask {
            switch musicRes {
            case .success(let list): songsByID["chart:music"] = list
            case .failure(let err): if firstError == nil { firstError = err }
            }
        }

        var playlists: [ProviderPlaylist] = []
        var hot: [ProviderSong] = []
        var music: [ProviderSong] = []
        var usedCovers = Set<URL>()

        for def in defs {
            guard let songs = songsByID[def.id], !songs.isEmpty else { continue }
            if def.id == "chart:hot" { hot = songs }
            if def.id == "chart:music" { music = songs }
            let covers = songs.compactMap(\.coverURL)
            let candidates = (def.id == "chart:hot" && covers.count > 2) ? Array(covers.dropFirst(2)) : covers
            let cover = candidates.first(where: { !usedCovers.contains($0) }) ?? covers.first
            if let cover { usedCovers.insert(cover) }
            playlists.append(BilibiliModels.playlist(
                handle: def.id,
                title: def.title,
                coverURL: cover,
                trackCount: songs.count,
                isOwned: false,
                kind: def.kind
            ))
        }
        if playlists.isEmpty && hot.isEmpty && music.isEmpty, let firstError {
            throw firstError
        }
        return (playlists, hot, music)
    }

    func toplists() async throws -> [ProviderPlaylist] {
        try await buildOverview(onlyCharts: true).playlists
    }

    func toplistPreview(id: Int) async throws -> ToplistPreview? {
        guard let item = try? store.catalogPlaylist(id) else { return nil }
        let handle = BilibiliModels.playlistHandle(of: item)
        guard handle.hasPrefix("chart:") else { return nil }
        let songs = try await loadChartSongs(chartID: handle)
        let tracks = try store.tracks(Array(songs.prefix(3)))
        return tracks.isEmpty ? nil : (tracks, [:], [:])
    }

    func recommendedPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        Array(try await buildOverview().playlists.prefix(limit))
    }

    func recommendedSongs() async throws -> [Track] {
        try store.tracks(try await loadChartSongs(chartID: "chart:music"))
    }

    func dailySongs() async throws -> [Track] {
        try store.tracks(try await loadChartSongs(chartID: "chart:hot"))
    }

    func personalFM() async throws -> [Track] {
        fmPage += 1
        let archives = try await fetchMusicFeedArchives(displayID: fmPage)
        return try store.tracks(try await resolveVideoRows(archives))
    }

    func similarSongs(id: Int, limit: Int) async throws -> [Track] {
        let song = try store.song(id)
        let (bvid, _) = try BilibiliModels.identity(of: song)
        let data = try await client.get("web-interface/archive/related", params: ["bvid": bvid], stage: .related)
        let rows = BilibiliModels.objectList(data).filter { row in
            guard row["bvid"]?.string != bvid else { return false }
            if row["pid_v2"]?.int == 1003 || row["tid_v2"]?.int == 1003 || row["pid_name_v2"]?.string == "音乐" {
                return true
            }
            if let tid = row["tid"]?.int, BilibiliConstants.musicTIDs.contains(tid) {
                return true
            }
            return false
        }
        return try store.tracks(try await resolveVideoRows(Array(rows.prefix(limit))))
    }

    func homeFeed() async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        try await homeFeed(refresh: false)
    }

    func homeFeed(refresh: Bool) async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        if refresh {
            fmPage += 1
            feedRevision = fmPage
        }
        let overview = try await buildOverview()
        var result: [HomeDiscoverySlot: HomeDiscoveryContent] = [:]
        if !overview.music.isEmpty {
            result[HomeDiscoverySlot("music")] = .songs(try store.tracks(overview.music))
        }
        if !overview.hot.isEmpty {
            result[HomeDiscoverySlot("hot")] = .songs(try store.tracks(overview.hot))
        }
        if !overview.playlists.isEmpty {
            result[HomeDiscoverySlot("collections")] = .playlists(try overview.playlists.map {
                try store.playlist($0, chart: $0.reference.pluginData?[BilibiliConstants.kindKey]?.string == "chart")
            })
        }
        return result
    }

    var exploreShelves: [ExploreShelf] {
        [ExploreShelf(title: String(localized: "哔哩哔哩音乐"), feed: ExploreFeed("music"), tier: .popular)]
    }

    func explorePage(_ feed: ExploreFeed, cursor: ExploreCursor) async throws -> ExplorePage {
        guard cursor.offset == 0 else { return ExplorePage(playlists: [], next: nil) }
        let items = try await buildOverview().playlists
        let summaries = try items.map {
            try store.playlist($0, chart: $0.reference.pluginData?[BilibiliConstants.kindKey]?.string == "chart")
        }
        return ExplorePage(playlists: summaries, next: nil)
    }
}

// MARK: - Lyrics

extension BilibiliPlatform: PlatformLyrics {
    private static let lyricLabelRegex = try! NSRegularExpression(pattern: #"歌[词詞]|\b(?:lyrics?|lrc)\b"#, options: .caseInsensitive)
    private static let lrcHeaderRegex = try! NSRegularExpression(pattern: #"^\s*\[(?:ti|ar):[^\]\n]+\]"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let auLinkRegex = try! NSRegularExpression(pattern: #"(?:bilibili\.com/audio/|\b)au([1-9]\d{0,12})\b"#, options: .caseInsensitive)
    private static let badSubtitleRegex = try! NSRegularExpression(pattern: #"自动|自動|机翻|機翻|[无無非]歌[词詞]|歌[词詞](?:解说|解析)|\b(?:ai|auto|no lyrics)\b"#, options: .caseInsensitive)
    private static let romanizedSubtitleRegex = try! NSRegularExpression(pattern: #"罗马|羅馬|拼音|romaji|romaniz|pinyin"#, options: .caseInsensitive)
    private static let translatedSubtitleRegex = try! NSRegularExpression(pattern: #"翻译|译文|翻譯|譯文|translation"#, options: .caseInsensitive)

    private static func matchesRegex(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    func lyric(for song: ProviderSong) async throws -> LyricResponse {
        let (bvid, cid) = try BilibiliModels.identity(of: song)
        let video = try await client.videoView(bvid: bvid)
        let pages = BilibiliModels.objectList(video["pages"])
        let part = pages.first(where: { $0["cid"]?.string == cid })
        let duration = BilibiliValidators.parseDurationSeconds(part?["duration"] ?? video["duration"])
        guard duration > 0 else { return Self.emptyLyrics }

        let desc = video["desc"]?.string ?? ""
        // 1. Embedded LRC in single-P video description.
        if pages.count <= 1,
           (Self.matchesRegex(Self.lyricLabelRegex, in: desc) || Self.matchesRegex(Self.lrcHeaderRegex, in: desc)),
           let embedded = BilibiliModels.parseEmbeddedLRC(desc, duration: duration) {
            return LyricResponse(lrc: .init(lyric: embedded), tlyric: nil, romalrc: nil, yrc: nil,
                                 ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil)
        }

        // 2. Official au-link lyric referenced in description.
        let descNS = desc as NSString
        if let match = Self.auLinkRegex.firstMatch(in: desc, range: NSRange(location: 0, length: descNS.length)) {
            let auID = descNS.substring(with: match.range(at: 1))
            if let info = try? await client.get(
                "https://www.bilibili.com/audio/music-service-c/web/song/info",
                params: ["sid": auID],
                stage: .lyrics,
                ttl: 300
            ),
               info["cid"]?.string == cid,
               info["aid"]?.string == video["aid"]?.string,
               abs((info["duration"]?.double ?? 0) - duration) <= 2,
               let lyricURL = BilibiliValidators.validSubtitleURL(info["lyric"]?.string),
               let rawText = try? await client.fetchText(url: lyricURL),
               let official = BilibiliModels.parseEmbeddedLRC(rawText, duration: duration) {
                return LyricResponse(lrc: .init(lyric: official), tlyric: nil, romalrc: nil, yrc: nil,
                                     ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil)
            }
        }

        // 3. Player v2 subtitles (human-authored lyric tracks only).
        let playerData = try await client.get(
            "player/wbi/v2",
            params: ["bvid": bvid, "cid": cid],
            sign: true,
            stage: .lyrics,
            ttl: 300
        )
        guard playerData["cid"]?.string == cid, playerData["bvid"]?.string == bvid,
              playerData["need_login_subtitle"]?.bool != true else {
            return Self.emptyLyrics
        }

        var originalURLs: [URL] = []
        var translatedURLs: [URL] = []
        var romanizedURLs: [URL] = []

        for row in BilibiliModels.objectList(playerData["subtitle"]?["subtitles"]) {
            let lan = row["lan"]?.string ?? ""
            let title = [row["lan_doc"], row["title"]].map(BilibiliValidators.cleanText).joined(separator: " ")
            if (row["type"]?.int ?? 0) != 0 || (row["ai_type"]?.int ?? 0) != 0 || lan.lowercased().hasPrefix("ai-") { continue }
            guard Self.matchesRegex(Self.lyricLabelRegex, in: title) else { continue }
            if Self.matchesRegex(Self.badSubtitleRegex, in: title) {
                continue
            }
            guard let subURL = BilibiliValidators.validSubtitleURL(row["subtitle_url"]?.string) else { continue }
            if Self.matchesRegex(Self.romanizedSubtitleRegex, in: title) {
                if !romanizedURLs.contains(subURL) { romanizedURLs.append(subURL) }
            } else if Self.matchesRegex(Self.translatedSubtitleRegex, in: title) {
                if !translatedURLs.contains(subURL) { translatedURLs.append(subURL) }
            } else {
                if !originalURLs.contains(subURL) { originalURLs.append(subURL) }
            }
        }

        guard !originalURLs.isEmpty else { return Self.emptyLyrics }

        // Download original candidates, translation, and romanization concurrently.
        let origCandidates = Array(originalURLs.prefix(2))
        let transURL = translatedURLs.first
        let romaURL = romanizedURLs.first

        async let origTextsTask = fetchSubtitleTexts(urls: origCandidates)
        async let transTextTask = fetchOptionalSubtitle(url: transURL)
        async let romaTextTask = fetchOptionalSubtitle(url: romaURL)

        let (origTexts, transText, romaText) = await (origTextsTask, transTextTask, romaTextTask)

        var mainLRC: String? = nil
        for text in origTexts {
            if let text, let parsed = BilibiliModels.parseSubtitleJSON(text, duration: duration) {
                mainLRC = parsed
                break
            }
        }
        guard let mainLRC else { return Self.emptyLyrics }

        var transLRC: String? = nil
        if let transText {
            let parsed = BilibiliModels.parseSubtitleJSON(transText, duration: duration)
            if parsed != mainLRC { transLRC = parsed }
        }
        var romaLRC: String? = nil
        if let romaText {
            let parsed = BilibiliModels.parseSubtitleJSON(romaText, duration: duration)
            if parsed != mainLRC && parsed != transLRC { romaLRC = parsed }
        }

        return LyricResponse(
            lrc: .init(lyric: mainLRC),
            tlyric: transLRC.map { .init(lyric: $0) },
            romalrc: romaLRC.map { .init(lyric: $0) },
            yrc: nil, ytlrc: nil, yromalrc: nil,
            lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil
        )
    }

    private static let emptyLyrics = LyricResponse(
        lrc: nil, tlyric: nil, romalrc: nil, yrc: nil, ytlrc: nil, yromalrc: nil,
        lyricUser: nil, transUser: nil, nolyric: true, uncollected: nil
    )

    private func fetchOptionalSubtitle(url: URL?) async -> String? {
        guard let url else { return nil }
        return try? await client.fetchText(url: url)
    }

    private func fetchSubtitleTexts(urls: [URL]) async -> [String?] {
        let client = self.client
        return await withTaskGroup(of: (Int, String?).self) { group in
            for (idx, url) in urls.enumerated() {
                group.addTask { (idx, try? await client.fetchText(url: url)) }
            }
            var slots: [String?] = Array(repeating: nil, count: urls.count)
            for await (idx, text) in group { slots[idx] = text }
            return slots
        }
    }
}

// MARK: - Comments

extension BilibiliPlatform: PlatformComments, PlatformCommentWriting {
    private static func mapComments(_ rows: [JSONValue]) -> [SongComment] {
        rows.compactMap { row -> SongComment? in
            guard let idStr = BilibiliValidators.numberID(row["rpid_str"] ?? row["rpid"]),
                  let commentID = Int(idStr) else { return nil }
            let content = BilibiliValidators.cleanText(row["content"]?["message"])
            let ctime = row["ctime"]?.double ?? 0
            guard !content.isEmpty, ctime > 0 else { return nil }
            return SongComment(
                commentId: commentID,
                user: SongComment.Author(
                    userId: row["mid"]?.int ?? 0,
                    nickname: BilibiliValidators.cleanText(row["member"]?["uname"]),
                    avatarUrl: BilibiliValidators.normalizeImageURL(row["member"]?["avatar"])?.absoluteString ?? ""
                ),
                content: content,
                time: ctime * 1000.0,
                likedCount: row["like"]?.int ?? 0,
                liked: row["action"]?.int == 1
            )
        }
    }

    func comments(for song: ProviderSong, sort: SongCommentSort, offset: Int, before: Double, limit: Int) async throws -> SongCommentsPage {
        let oid = try await aid(of: song)
        let page = 1 + (offset / 20)
        let data = try await client.get(
            "v2/reply",
            params: [
                "oid": oid,
                "type": "1",
                "sort": sort == .latest ? "0" : "2",
                "pn": String(page),
                "ps": "20"
            ],
            stage: .comments,
            ttl: 30,
            group: "comments"
        )
        let allItems = Self.mapComments(BilibiliModels.objectList(data["replies"]))
        let start = offset % 20
        let items = start < allItems.count ? Array(allItems[start..<min(start + limit, allItems.count)]) : []
        let total = data["page"]?["count"]?.int ?? 0
        let hasMore = !items.isEmpty && (offset + items.count < total)
        let hotItems = sort == .hot ? items : (offset == 0 ? Self.mapComments(BilibiliModels.objectList(data["hots"])) : [])
        return SongCommentsPage(
            comments: items,
            hotComments: hotItems,
            total: total,
            more: hasMore,
            hasMore: hasMore
        )
    }

    func likeComment(trackID: Int, commentID: Int, like: Bool) async throws {
        let song = try store.song(trackID)
        let oid = try await aid(of: song)
        _ = try await client.post("v2/reply/action", form: [
            "type": "1",
            "oid": oid,
            "rpid": String(commentID),
            "action": like ? "1" : "0"
        ], stage: .comments)
        await client.invalidate(group: "comments")
    }

    func sendComment(trackID: Int, content: String, replyingTo commentID: Int?) async throws {
        let song = try store.song(trackID)
        let oid = try await aid(of: song)
        let reply = commentID.map(String.init) ?? "0"
        _ = try await client.post("v2/reply/add", form: [
            "type": "1",
            "oid": oid,
            "message": content,
            "root": reply,
            "parent": reply,
            "plat": "1"
        ], stage: .comments)
        await client.invalidate(group: "comments")
    }

    func deleteComment(trackID: Int, commentID: Int) async throws {
        let song = try store.song(trackID)
        let oid = try await aid(of: song)
        _ = try await client.post("v2/reply/del", form: [
            "type": "1",
            "oid": oid,
            "rpid": String(commentID)
        ], stage: .comments)
        await client.invalidate(group: "comments")
    }
}
