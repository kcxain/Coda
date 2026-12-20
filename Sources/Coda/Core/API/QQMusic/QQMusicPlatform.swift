import Foundation

/// Pure-native Swift QQ Music platform adapter.
/// Zero JavaScriptCore, zero WebKit — pure URLSession, CryptoKit, CommonCrypto, and Security.
@MainActor
final class QQMusicPlatform: MusicPlatform {
    static let shared = QQMusicPlatform()

    let client = QQMusicClient.shared

    private let sessionKey = "qqmusic.session.v1"
    private let profileKey = "qqmusic.profile.v1"
    private let legacyCookieKey = "beans.qqmusic.cookie.v1"
    private let legacyNicknameKey = "beans.qqmusic.nickname.v1"

    private struct StoredProfile: Codable {
        let userID: String
        let nickname: String
        let avatarURL: String?
    }

    private var cachedProfile: PlatformProfile?
    var fmPage = 1
    var cachedExploreShelves: [ExploreShelf] = [.recommended]
    var categoryIDByName: [String: Int] = [:]

    nonisolated let descriptor = PlatformDescriptor(
        provider: .qq,
        name: "QQ 音乐",
        shortName: "QQ音乐",
        palette: [0x12B86E, 0xF5CC1B, 0x0B8F72, 0x8ED65A],
        endpoints: [
            .login: PlatformEndpoint("ptqrlogin / wechat qr / LoginServer"),
            .profile: PlatformEndpoint("UnifiedHomepageSrv.GetHomepageHeader"),
            .playRanking: PlatformEndpoint("ListenReportSvr.GetRank"),
            .recommendedPlaylists: PlatformEndpoint("PlaylistSquare.GetRecommendFeed"),
            .recommendedSongs: PlatformEndpoint("MbTrackRadioSvr.get_radio_track"),
            .personalizedSuggestions: PlatformEndpoint("TrackRelationServer.GetSimilarSongs"),
            .dailySongs: PlatformEndpoint("aiDissInfo.uniform_get_Dissinfo"),
            .personalFM: PlatformEndpoint("TrackRelationServer.GetRadarSong"),
            .newAlbums: PlatformEndpoint("NewAlbumServer.get_new_album_info"),
            .topArtists: PlatformEndpoint("SingerList.GetSingerListIndex"),
            .toplists: PlatformEndpoint("fcg_myqq_toplist"),
            .toplistSongs: PlatformEndpoint("fcg_v8_toplist_cp / ToplistInfoServer.GetDetail"),
            .playlistDetail: PlatformEndpoint("DissInfo.CgiGetDiss / fcg_ucc_getcdinfo_byids_cp"),
            .songDetails: PlatformEndpoint("pf_song_detail_svr.get_song_detail_yqq"),
            .userPlaylists: PlatformEndpoint("PlaylistBaseRead.GetPlaylistByUin"),
            .likedSongs: PlatformEndpoint("DissInfo.CgiGetDiss (dirid=201)"),
            .favoriteChanges: PlatformEndpoint("PlaylistDetailWrite.AddSonglist / DelSonglist"),
            .collectionAlbums: PlatformEndpoint("AlbumFavWrite / fcg_get_profile_order_asset"),
            .collectionArtists: PlatformEndpoint("RelationList.GetFollowSingerList / ConcernSystemServer"),
            .searchSongs: PlatformEndpoint("SearchCgiService.DoSearchForQQMusicLite"),
            .searchArtists: PlatformEndpoint("SearchCgiService.DoSearchForQQMusicLite"),
            .searchAlbums: PlatformEndpoint("SearchCgiService.DoSearchForQQMusicLite"),
            .searchPlaylists: PlatformEndpoint("SearchCgiService.DoSearchForQQMusicLite"),
            .searchSuggestions: PlatformEndpoint("HotkeyService / SmartBoxCgi"),
            .albumDetail: PlatformEndpoint("AlbumSongList.GetAlbumSongList"),
            .artistDetail: PlatformEndpoint("SingerInfoInter.GetSingerDetail / GetSingerSongList"),
            .artistAlbums: PlatformEndpoint("AlbumListServer.GetAlbumList"),
            .similarArtists: PlatformEndpoint("SimilarSingerSvr.GetSimilarSingerList"),
            .playback: PlatformEndpoint("vkey.GetVkeyServer / music.vkey.GetEVkey"),
            .audioQualities: PlatformEndpoint("pf_song_detail_svr + vkey probe"),
            .lyrics: PlatformEndpoint("PlayLyricInfo.GetPlayLyricInfo / fcg_query_lyric_new"),
            .comments: PlatformEndpoint("fcg_global_comment_h5"),
            .playlistCreation: PlatformEndpoint("PlaylistBaseWrite.AddPlaylist"),
            .playlistDeletion: PlatformEndpoint("PlaylistBaseWrite.DelPlaylist"),
            .playlistTrackAddition: PlatformEndpoint("PlaylistDetailWrite.AddSonglist / DelSonglist"),
            .playlistChanges: PlatformEndpoint("PlaylistBaseWrite.EditPlaylist"),
            .playlistSubscriptions: PlatformEndpoint("PlaylistFavWrite.FavPlaylist / CancelFavPlaylist"),
            .cloud: PlatformEndpoint("WeiyunMusicRead.GetMatchAudio"),
        ],
        dailySongsTitle: "每日 30 首",
        playlistSectionTitle: String(localized: "我的歌单"),
        renamesPlaylists: true,
        homeModules: [.similar, .discovery(.newSongs), .discovery(.playlists), .discovery(.radios), .albums, .artists],
        homeFeed: [
            HomeFeedBlock(slot: .playlists, title: String(localized: "推荐歌单"), layout: .playlists, isOptional: true),
            HomeFeedBlock(slot: .trending, title: String(localized: "近期热播"), layout: .songs, isOptional: true),
            HomeFeedBlock(slot: .newSongs, title: String(localized: "新歌速递"), layout: .songs, isOptional: true),
            HomeFeedBlock(slot: .radios, title: String(localized: "电台"), layout: .playlists, requiresLogin: true, isOptional: true),
        ],
        audioSource: NativePlatformAudioSource(provider: .qq),
        homeContinuousMix: .guessYouLike,
        listsUnmatchedCloudFiles: true,
        offersSongRelatedPage: true,
        likedSongsAlwaysAvailable: true
    )

    private init() {
        loadSavedSession()
        client.onCredentialsRenewed = { [weak self] updated in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.persistSession(updated)
                NotificationCenter.default.post(name: .qqLoginDidUpdate, object: nil)
            }
        }
    }

    // MARK: - Local Persistence

    private func loadSavedSession() {
        let store = ProviderCredentialDefaults.shared
        if let data = store.data(forKey: sessionKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data),
           QQMusicAuth.isLoggedIn(saved) {
            client.setCookies(saved)
        } else if let legacy = loadLegacyCookies(), QQMusicAuth.isLoggedIn(legacy) {
            client.setCookies(legacy)
        }

        if let data = store.data(forKey: profileKey),
           let saved = try? JSONDecoder().decode(StoredProfile.self, from: data),
           !saved.userID.isEmpty {
            cachedProfile = PlatformProfile(userID: saved.userID, nickname: saved.nickname, avatarURL: saved.avatarURL)
        } else if client.isLoggedIn {
            let uid = client.uin
            let legacyNick = store.string(forKey: legacyNicknameKey)
            let nick = QQMusicAuth.usableNickname(legacyNick) ?? QQMusicAuth.fallbackNickname(from: client.cookies)
            let avatar = client.cookies["logo"] ?? client.cookies["avatar"]
            cachedProfile = PlatformProfile(userID: uid, nickname: nick, avatarURL: avatar)
        }
    }

    private func loadLegacyCookies() -> [String: String]? {
        let store = ProviderCredentialDefaults.shared
        if let dict = store.dictionary(forKey: legacyCookieKey) {
            var map: [String: String] = [:]
            for (k, v) in dict {
                let s = QQMusicHelpers.str(v)
                if !s.isEmpty { map[k] = s }
            }
            if !map.isEmpty { return map }
        }
        if let raw = store.string(forKey: legacyCookieKey), !raw.isEmpty {
            var map: [String: String] = [:]
            for pair in raw.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    let k = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    let v = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !k.isEmpty && !v.isEmpty { map[k] = v }
                }
            }
            if !map.isEmpty { return map }
        }
        return nil
    }

    @discardableResult
    private func persistSession(_ credentials: [String: String]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(credentials) else { return false }
        return ProviderCredentialDefaults.shared.set(data, forKey: sessionKey)
    }

    private func persistProfile(_ profile: PlatformProfile?) {
        cachedProfile = profile
        let store = ProviderCredentialDefaults.shared
        guard let profile else {
            store.removeObject(forKey: profileKey)
            return
        }
        let stored = StoredProfile(userID: profile.userID, nickname: profile.nickname, avatarURL: profile.avatarURL)
        if let data = try? JSONEncoder().encode(stored) {
            store.set(data, forKey: profileKey)
        }
    }

    // MARK: - PlatformSession

    var hasSession: Bool { client.isLoggedIn }

    func sessionUserID(among saved: [MusicAccount]) -> String {
        guard hasSession else { return "" }
        let uid = client.uin
        if !uid.isEmpty, uid != "0" { return uid }
        return saved.first(where: { $0.provider == .qq && $0.credentials == client.cookies })?.userID ?? ""
    }

    var activeUserID: String { hasSession ? client.uin : "" }

    var sessionCredentials: [String: String] { client.cookies }

    var sessionProfile: PlatformProfile? {
        guard hasSession else { return nil }
        let uid = client.uin
        if let cachedProfile, cachedProfile.userID == uid { return cachedProfile }
        let fallback = PlatformProfile(
            userID: uid,
            nickname: QQMusicAuth.fallbackNickname(from: client.cookies),
            avatarURL: client.cookies["logo"] ?? client.cookies["avatar"]
        )
        return fallback
    }

    func restoreSession(_ account: MusicAccount) throws {
        guard account.provider == .qq else { throw MusicProviderError.unsupported }
        let creds = account.credentials
        guard persistSession(creds) else {
            throw MusicProviderError.storage(ProviderCredentialDefaults.shared.lastError ?? -1)
        }
        client.setCookies(creds)
        fmPage = 1
        let nick = account.nickname.isEmpty ? QQMusicAuth.fallbackNickname(from: creds) : account.nickname
        let avatar = account.avatarURL ?? creds["logo"] ?? creds["avatar"]
        persistProfile(PlatformProfile(userID: account.userID, nickname: nick, avatarURL: avatar))
        NotificationCenter.default.post(name: .qqLoginDidUpdate, object: nil)
    }

    func adoptRenewedSession(_ credentials: [String: String]) {
        guard QQMusicAuth.isLoggedIn(credentials) else { return }
        client.setCookies(credentials)
        persistSession(credentials)
        NotificationCenter.default.post(name: .qqLoginDidUpdate, object: nil)
    }

    func clearSession() throws {
        client.clearCookies()
        fmPage = 1
        let store = ProviderCredentialDefaults.shared
        store.removeObject(forKey: sessionKey)
        store.removeObject(forKey: profileKey)
        store.removeObject(forKey: legacyCookieKey)
        store.removeObject(forKey: legacyNicknameKey)
        cachedProfile = nil
        NotificationCenter.default.post(name: .qqLoginDidUpdate, object: nil)
    }

    func makeQRLogin() -> PlatformQRLogin? {
        QQMusicQRLogin()
    }

    func prepareSession() async {
        guard hasSession else { return }
        _ = await client.renewCredential(force: false)
    }

    func maintainSession(onRenewed: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard hasSession, client.nextRenewalCheckSeconds() != nil else { return nil }
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.hasSession else { return }
                let renewed = await self.client.renewCredential(force: false)
                if renewed { onRenewed() }
                guard let nextSeconds = self.client.nextRenewalCheckSeconds() else { return }
                do {
                    try await Task.sleep(for: .seconds(nextSeconds))
                } catch {
                    return
                }
            }
        }
    }

    func refreshSessionProfile() async -> Bool {
        guard hasSession else { return false }
        let creds = client.cookies
        guard let fresh = try? await client.fetchProfile(for: creds) else { return false }
        guard fresh != cachedProfile else { return false }
        persistProfile(fresh)
        return true
    }

    func identify(credentials: [String: String], nickname: String, readsProfile: Bool) async throws -> PlatformProfile {
        let uid = QQMusicAuth.uin(of: credentials)
        guard QQMusicAuth.isLoggedIn(credentials), !uid.isEmpty, uid != "0" else {
            throw QQMusicRPCError.authRequired("QQ 登录信息无效")
        }
        if readsProfile {
            if let fetched = try? await client.fetchProfile(for: credentials) {
                return fetched
            }
        }
        let resolvedNick = QQMusicAuth.usableNickname(nickname) ?? QQMusicAuth.fallbackNickname(from: credentials)
        let avatar = credentials["logo"] ?? credentials["avatar"]
        return PlatformProfile(userID: uid, nickname: resolvedNick, avatarURL: avatar)
    }

    func acceptsImported(_ account: MusicAccount) -> Bool {
        guard account.provider == .qq, QQMusicAuth.isLoggedIn(account.credentials) else { return false }
        guard !QQMusicAuth.loginKey(of: account.credentials).isEmpty else { return false }
        let uid = QQMusicAuth.uin(of: account.credentials)
        return !uid.isEmpty && uid != "0"
    }

    func validity(of account: MusicAccount) async throws -> MusicAccountValidity {
        await client.sessionValidity(for: account.credentials)
    }

    func membership(of account: MusicAccount) async throws -> (MusicMembership, PlatformProfile?) {
        let creds = account.credentials
        let json = try await client.fetchMembershipResponse(for: creds)
        let membership = MusicMembership.qq(json)
        var profile: PlatformProfile?
        if account.avatarURL == nil || QQMusicAuth.isPlaceholderNickname(account.nickname) {
            profile = try? await client.fetchProfile(for: creds)
        }
        return (membership, profile)
    }
}

// MARK: - PlatformSongCatalog

extension QQMusicPlatform: PlatformSongCatalog {
    func registerReferences(of song: ProviderSong) {
        guard case .qq(let ref) = song.reference else { return }
        let store = PlatformCatalogStore.shared
        for artist in ref.artists ?? [] where !artist.id.isEmpty {
            let key = PlatformCatalogStore.identifier(provider: .qq, kind: "artist", value: artist.id)
            if store.catalog.artists[key] == nil {
                store.catalog.artists[key] = artist
            }
        }
        if let albumMID = ref.albumMID, !albumMID.isEmpty {
            let key = PlatformCatalogStore.identifier(provider: .qq, kind: "album", value: albumMID)
            if store.catalog.albums[key] == nil {
                store.catalog.albums[key] = ProviderAlbum(
                    id: albumMID,
                    name: song.album,
                    artistName: song.artists,
                    coverURL: song.coverURL ?? QQMusicHelpers.photoURL(mid: albumMID),
                    source: .qq
                )
            }
        }
    }

    func credits(of song: ProviderSong, names: (artists: [ArtistRef], album: AlbumRef)) -> (artists: [ArtistRef], album: AlbumRef) {
        guard case .qq(let ref) = song.reference else { return names }
        let artists: [ArtistRef]
        if let refs = ref.artists, !refs.isEmpty {
            artists = refs.map {
                ArtistRef(
                    id: $0.id.isEmpty ? 0 : PlatformCatalogStore.identifier(provider: .qq, kind: "artist", value: $0.id),
                    name: $0.name
                )
            }
        } else {
            artists = names.artists
        }
        let album: AlbumRef
        if let albumMID = ref.albumMID, !albumMID.isEmpty {
            album = AlbumRef(
                id: PlatformCatalogStore.identifier(provider: .qq, kind: "album", value: albumMID),
                name: song.album,
                picUrl: names.album.picUrl
            )
        } else {
            album = names.album
        }
        return (artists, album)
    }
}

// MARK: - PlatformStreamInvalidation

extension QQMusicPlatform: PlatformStreamInvalidation {
    func invalidateCachedStream(for trackID: Int) async {
        let song = (try? PlatformCatalogStore.shared.song(trackID)) ?? PlatformCatalogStore.shared.catalog.songs[trackID]
        guard let song, song.source == .qq,
              let mid = song.qq?.mid, !mid.isEmpty else { return }
        client.invalidateStream(songmid: mid)
    }
}

// MARK: - PlatformPlayback & PlatformAudioQualities

extension QQMusicPlatform: PlatformPlayback, PlatformAudioQualities {
    func stream(for song: ProviderSong, quality: ProviderAudioQuality, level: String, single: Bool) async throws -> PlatformStream {
        guard let mid = song.qq?.mid, !mid.isEmpty else {
            if single { throw PlaybackRestriction(reason: "QQ 音乐歌曲缺少 songmid") }
            return PlatformStream(url: nil)
        }
        let requested = AudioQuality(rawValue: level)
            ?? AudioQuality(rawValue: quality.rawValue)
            ?? .jymaster
        let resolved = await client.resolvePlayback(
            songmid: mid,
            mediaMid: song.qq?.mediaMid,
            quality: requested,
            knownDuration: song.duration
        )
        guard let result = resolved.result else {
            if single {
                let message = resolved.refusal?.message ?? "没有返回播放地址"
                throw PlaybackRestriction(reason: message)
            }
            return PlatformStream(url: nil)
        }

        var finalURLString = result.url
        if result.isEncrypted, let ekey = result.ekey, !ekey.isEmpty, let url = URL(string: result.url) {
            finalURLString = ContentDecryption.carrying(.qmc, key: ekey, url).absoluteString
        }

        let durationSec = result.durationSeconds ?? (song.duration > 0 ? song.duration : nil)
        let durationMS = durationSec.map { Int(($0 * 1000).rounded()) }
        let estimatedBitrate: Int?
        if let size = result.fileSize, let dur = durationSec, dur > 0 {
            estimatedBitrate = Int((Double(size) * 8.0 / dur).rounded())
        } else {
            estimatedBitrate = QQAudioBRSpec.all[result.br]?.nominalBitrate
        }
        let specExt = QQAudioBRSpec.all[result.br]?.ext
        let format: String?
        if let specExt {
            format = specExt.hasPrefix("mflac") ? "flac" : specExt
        } else {
            format = nil
        }

        return PlatformStream(
            url: finalURLString,
            durationMS: durationMS,
            bitrate: estimatedBitrate,
            size: result.fileSize,
            format: format,
            level: result.quality.rawValue
        )
    }

    func knownQualities(for song: ProviderSong, id: Int) async throws -> [AudioQuality] {
        guard let mid = song.qq?.mid, !mid.isEmpty,
              let detail = await client.songDetail(songmid: mid) else { return [] }
        return QQAudioBRSpec.tierSizeFields.compactMap { tier, field in
            guard let bytes = detail.fileSizes[field], bytes > 0 else { return nil }
            return tier
        }
    }

    func qualityOptions(for song: ProviderSong, id: Int) async throws -> [AudioQualityOption] {
        guard let mid = song.qq?.mid, !mid.isEmpty else { return [] }
        let detail = await client.songDetail(songmid: mid)
        var ratesByTier: [AudioQuality: Double] = [:]
        if let detail, let dur = detail.duration, dur > 0 {
            for (tier, field) in QQAudioBRSpec.tierSizeFields {
                if let bytes = detail.fileSizes[field], bytes > 0 {
                    ratesByTier[tier] = (bytes * 8.0) / dur
                }
            }
        }
        let hasRates = !ratesByTier.isEmpty
        var options: [AudioQualityOption] = []
        var refusal: QQPlaybackRefusal?

        func fmtTitle(_ quality: AudioQuality, bps: Double?) -> String {
            let base = QQMusicConstants.tierDisplayName(quality)
            if let bps, bps > 0 {
                return "\(base) · 约 \(Int((bps / 1000).rounded())) kbps"
            }
            return base
        }
        func isPremium(_ q: AudioQuality) -> Bool {
            q == .jyeffect || q == .sky || q == .jymaster
        }

        let tiersToProbe = QQMusicConstants.offeredTiers.filter { cand in
            let listed = ratesByTier[cand] != nil
            if hasRates && !listed { return false }
            if !hasRates && isPremium(cand) { return false }
            return true
        }
        let mediaMid = song.qq?.mediaMid
        let knownDuration = song.duration
        let client = self.client
        let probed = await withTaskGroup(of: (Int, AudioQuality, QQMusicClient.PlaybackResolution).self) { group in
            for (idx, cand) in tiersToProbe.enumerated() {
                group.addTask {
                    let ans = await client.resolvePlayback(
                        songmid: mid,
                        mediaMid: mediaMid,
                        quality: cand,
                        knownDuration: knownDuration
                    )
                    return (idx, cand, ans)
                }
            }
            var results: [(Int, AudioQuality, QQMusicClient.PlaybackResolution)] = []
            results.reserveCapacity(tiersToProbe.count)
            for await item in group { results.append(item) }
            return results.sorted { $0.0 < $1.0 }
        }

        for (_, cand, ans) in probed {
            let listed = ratesByTier[cand] != nil
            let title = fmtTitle(cand, bps: ratesByTier[cand])
            guard let result = ans.result else {
                refusal = QQPlaybackRefusal.moreTelling(refusal, ans.refusal)
                if listed, let ref = ans.refusal, ref.isDefinite {
                    options.append(AudioQualityOption(quality: cand, title: title, restriction: ref.message))
                }
                continue
            }
            let served = result.quality
            let servedTitle = fmtTitle(served, bps: ratesByTier[served])
            let servedSpec = QQAudioBRSpec.all[result.br]
            let tierMatches = served == cand || servedSpec?.tier == cand
            if !tierMatches {
                let servedIdx = QQMusicConstants.tiers.firstIndex(of: served) ?? 0
                let candIdx = QQMusicConstants.tiers.firstIndex(of: cand) ?? 0
                if listed && (servedIdx < candIdx || isPremium(cand)) {
                    options.append(AudioQualityOption(
                        quality: cand,
                        title: title,
                        restriction: "当前账号无此音质的播放权限，实际可播放\(servedTitle)"
                    ))
                } else if !listed && !options.contains(where: { $0.quality == served }) {
                    options.append(AudioQualityOption(quality: served, title: servedTitle))
                }
                continue
            }
            if served != cand {
                options.append(AudioQualityOption(quality: cand, title: title).served(served, title: servedTitle))
            } else {
                options.append(AudioQualityOption(quality: cand, title: servedTitle))
            }
        }
        if options.isEmpty, let refusal, refusal.isDefinite {
            throw PlaybackRestriction(reason: refusal.message)
        }
        return options
    }
}

// MARK: - PlatformLyrics

extension QQMusicPlatform: PlatformLyrics {
    private static let bracketTagRegex = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#)
    private static let lrcStampRegex = try! NSRegularExpression(pattern: #"\[\d{1,3}:\d{2}"#)
    private static let qrcStampRegex = try! NSRegularExpression(pattern: #"\[\d+,\d+\]"#)

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private func fetchPlayLyricInfo(songID: Int, mid: String, requestsQRC: Bool) async throws -> [String: Any] {
        let body: [String: Any] = [
            "comm": ["ct": 11, "cv": "1003006", "uin": 0, "tmeAppID": "qqmusiclight"],
            "req_0": [
                "module": "music.musichallSong.PlayLyricInfo",
                "method": "GetPlayLyricInfo",
                "param": [
                    "songID": songID, "songMID": mid, "crypt": 1, "ct": 19, "cv": 2111,
                    "trans": 1, "roma": 1, "qrc": requestsQRC ? 1 : 0,
                    "qrc_t": 0, "lrc_t": 0, "trans_t": 0, "type": 0,
                ],
            ],
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let encoded = QQMusicHelpers.percentEncode(String(decoding: bodyData, as: UTF8.self))
        let json = try await client.httpGet("\(QQMusicConstants.musicuURL)?data=\(encoded)")
        guard QQMusicHelpers.int(json["code"]) == 0,
              let req = json["req_0"] as? [String: Any],
              QQMusicHelpers.int(req["code"]) == 0,
              let data = req["data"] as? [String: Any] else {
            throw QQMusicRPCError.invalidResponse("QQ 音乐歌词返回异常")
        }
        return data
    }

    private static func decodeLyricPayload(_ raw: Any?, base64Encoded: Bool) -> String? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        if !base64Encoded { return AlternativeLyricsAPI.decodeEntities(text) }
        if let decrypted = try? ContentDecryption.lyrics(.qrc, text), !decrypted.isEmpty {
            return decrypted
        }
        if let data = Data(base64Encoded: text), let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty {
            return AlternativeLyricsAPI.decodeEntities(utf8)
        }
        return nil
    }

    private static func cleanTranslation(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let cleaned = text
            .components(separatedBy: .newlines)
            .filter { line in
                let ns = line as NSString
                return bracketTagRegex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines) != "//"
            }
            .joined(separator: "\n")
        return hasMatch(lrcStampRegex, in: cleaned) ? cleaned : nil
    }

    private static func readableTranslation(_ raw: Any?) -> String? {
        guard let val = raw as? String, !val.isEmpty else { return nil }
        var decoded = val
        if let data = Data(base64Encoded: val), let utf8 = String(data: data, encoding: .utf8), !utf8.isEmpty {
            decoded = utf8
        }
        return cleanTranslation(AlternativeLyricsAPI.decodeEntities(decoded))
    }

    func lyric(for song: ProviderSong) async throws -> LyricResponse {
        guard let mid = song.qq?.mid, !mid.isEmpty else {
            throw QQMusicRPCError.notFound("QQ 音乐歌曲缺少 songmid")
        }
        let songID = max(0, song.id)
        var cachedTrans: String?

        // Single GetPlayLyricInfo RPC (works by songMID even when song.id <= 0).
        // Derives LRC lines directly from YRC without issuing a redundant 2nd serial RPC.
        if let payload = try? await fetchPlayLyricInfo(songID: songID, mid: mid, requestsQRC: true) {
            let trans = Self.cleanTranslation(Self.decodeLyricPayload(payload["trans"], base64Encoded: true))
            cachedTrans = trans
            if let text = Self.decodeLyricPayload(payload["lyric"], base64Encoded: true) {
                if AlternativeLyricsAPI.isQQInstrumental(text) {
                    return AlternativeLyricsAPI.instrumentalResponse()
                }
                let roma = Self.decodeLyricPayload(payload["roma"], base64Encoded: true)
                let looksQRC = text.contains("<Lyric_1") || Self.hasMatch(Self.qrcStampRegex, in: text)
                if looksQRC {
                    let yrc = QRCLyricNormalizer.normalize(text)
                    if !yrc.isEmpty {
                        let lines = LyricsParser.parseYRC(yrc)
                        if lines.contains(where: { $0.words?.isEmpty == false }) {
                            let generatedLRC = lines.map { line in
                                let ms = Int((line.time * 1000).rounded())
                                return String(format: "[%02d:%02d.%03d]%@", ms / 60000, ms / 1000 % 60, ms % 1000, line.text)
                            }.joined(separator: "\n")
                            let yromalrc = roma.flatMap { r -> String? in
                                let norm = QRCLyricNormalizer.normalize(r)
                                return norm.isEmpty ? nil : norm
                            }
                            let plainRoma = roma.flatMap { Self.hasMatch(Self.lrcStampRegex, in: $0) ? $0 : nil }
                            return LyricResponse(
                                lrc: .init(lyric: generatedLRC),
                                tlyric: trans.map { .init(lyric: $0) },
                                romalrc: plainRoma.map { .init(lyric: $0) },
                                yrc: .init(lyric: yrc),
                                ytlrc: nil,
                                yromalrc: yromalrc.map { .init(lyric: $0) },
                                lyricUser: nil,
                                transUser: nil,
                                nolyric: nil,
                                uncollected: nil
                            )
                        }
                    }
                }
                if Self.hasMatch(Self.lrcStampRegex, in: text) {
                    let plainRoma = roma.flatMap { Self.hasMatch(Self.lrcStampRegex, in: $0) ? $0 : nil }
                    return LyricResponse(
                        lrc: .init(lyric: text),
                        tlyric: trans.map { .init(lyric: $0) },
                        romalrc: plainRoma.map { .init(lyric: $0) },
                        yrc: nil,
                        ytlrc: nil,
                        yromalrc: nil,
                        lyricUser: nil,
                        transUser: nil,
                        nolyric: nil,
                        uncollected: nil
                    )
                }
            }
        }

        let url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(QQMusicHelpers.percentEncode(mid))&format=json&nobase64=1&g_tk=5381&platform=yqq"
        let json = try await client.httpGet(url, referer: "https://c.y.qq.com/")
        let original = AlternativeLyricsAPI.decodeEntities(QQMusicHelpers.str(json["lyric"]))
        if AlternativeLyricsAPI.isQQInstrumental(original) {
            return AlternativeLyricsAPI.instrumentalResponse()
        }
        let trans = Self.readableTranslation(json["trans"]) ?? cachedTrans
        return LyricResponse(
            lrc: .init(lyric: original),
            tlyric: trans.map { .init(lyric: $0) },
            romalrc: nil,
            yrc: nil,
            ytlrc: nil,
            yromalrc: nil,
            lyricUser: nil,
            transUser: nil,
            nolyric: original.isEmpty ? true : nil,
            uncollected: nil
        )
    }
}

// MARK: - PlatformComments

extension QQMusicPlatform: PlatformComments {
    private static func mapComments(_ rows: [[String: Any]]) -> [SongComment] {
        var seen = Set<String>()
        var out: [SongComment] = []
        out.reserveCapacity(rows.count)
        for item in rows {
            let rootID = QQMusicHelpers.str(item["rootcommentid"])
            let commentID = QQMusicHelpers.str(item["commentid"])
            let key = "\(rootID)_\(commentID)"
            guard key != "_", seen.insert(key).inserted else { continue }
            let rawContent = QQMusicHelpers.str(item["rootcommentcontent"])
            let content = QQMusicHelpers.decodeCommentEmoji(rawContent).replacingOccurrences(of: "\\n", with: "\n")
            guard !content.isEmpty else { continue }
            var nick = QQMusicHelpers.str(item["nick"])
            if nick.isEmpty { nick = QQMusicHelpers.str(item["rootcommentnick"]) }
            if nick.hasPrefix("@") { nick = String(nick.dropFirst()) }
            let avatarURL = QQMusicHelpers.normalizedImageURL(item["avatarurl"])?.absoluteString ?? ""
            let t = QQMusicHelpers.double(item["time"]) ?? 0
            let timeMS = (t > 0 ? t : Date().timeIntervalSince1970) * 1000.0
            let stableID = Int(commentID) ?? PlatformCatalogStore.identifier(provider: .qq, kind: "comment", value: key)
            out.append(SongComment(
                commentId: stableID,
                user: SongComment.Author(userId: 0, nickname: nick, avatarUrl: avatarURL),
                content: content,
                time: timeMS,
                likedCount: QQMusicHelpers.int(item["praisenum"])
            ))
        }
        return out
    }

    func comments(for song: ProviderSong, sort: SongCommentSort, offset: Int, before: Double, limit: Int) async throws -> SongCommentsPage {
        var songID = song.id
        if songID <= 0, let mid = song.qq?.mid, !mid.isEmpty {
            if let json = try? await client.musicu([
                "comm": ["ct": 24, "cv": 0, "uin": "0"],
                "songinfo": ["module": "music.pf_song_detail_svr", "method": "get_song_detail_yqq", "param": ["song_mid": mid]],
            ]),
               let songinfo = json["songinfo"] as? [String: Any],
               let data = songinfo["data"] as? [String: Any],
               let track = data["track_info"] as? [String: Any] {
                songID = QQMusicHelpers.int(track["id"])
            }
        }
        let pageSize = min(max(limit, 1), 25)
        let safeOffset = max(offset, 0)
        let pageNum = safeOffset / pageSize
        let start = safeOffset % pageSize
        let cmd = (sort == .hot && safeOffset > 0) ? "6" : "8"
        let json = try await client.postForm(
            "https://c.y.qq.com/base/fcgi-bin/fcg_global_comment_h5.fcg?format=json&cid=205360772&reqtype=2",
            body: [
                "biztype": "1",
                "topid": String(songID),
                "LoginUin": "0",
                "cmd": cmd,
                "pagenum": String(pageNum),
                "pagesize": String(pageSize),
            ]
        )

        let hotBlock = json["hot_comment"] as? [String: Any]
        let normalBlock = json["comment"] as? [String: Any]

        if sort == .hot {
            let primaryRaw: [[String: Any]]
            let total: Int
            if safeOffset == 0 {
                let hotList = hotBlock?["commentlist"] as? [[String: Any]] ?? []
                if !hotList.isEmpty {
                    primaryRaw = hotList
                    let hotTotal = QQMusicHelpers.int(hotBlock?["commenttotal"])
                    total = hotTotal > 0 ? hotTotal : hotList.count
                } else {
                    primaryRaw = normalBlock?["commentlist"] as? [[String: Any]] ?? []
                    total = QQMusicHelpers.int(normalBlock?["commenttotal"])
                }
            } else {
                let pagedHot = (normalBlock?["commentlist"] as? [[String: Any]]) ?? (hotBlock?["commentlist"] as? [[String: Any]]) ?? []
                primaryRaw = pagedHot
                let t1 = QQMusicHelpers.int(normalBlock?["commenttotal"])
                let t2 = QQMusicHelpers.int(hotBlock?["commenttotal"])
                total = t1 > 0 ? t1 : t2
            }
            let mapped = Self.mapComments(primaryRaw)
            let sliced = start < mapped.count ? Array(mapped[start..<min(start + limit, mapped.count)]) : []
            let hasMore = !sliced.isEmpty && (safeOffset + sliced.count < total)
            return SongCommentsPage(comments: [], hotComments: sliced, total: total, more: hasMore, hasMore: hasMore)
        } else {
            let normalRaw = normalBlock?["commentlist"] as? [[String: Any]] ?? []
            let total = QQMusicHelpers.int(normalBlock?["commenttotal"])
            let mapped = Self.mapComments(normalRaw)
            let sliced = start < mapped.count ? Array(mapped[start..<min(start + limit, mapped.count)]) : []
            let hasMore = !sliced.isEmpty && (safeOffset + sliced.count < total)
            return SongCommentsPage(comments: sliced, hotComments: [], total: total, more: hasMore, hasMore: hasMore)
        }
    }
}
