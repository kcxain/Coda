import Foundation

// MARK: - Search

extension QQMusicPlatform: PlatformSearching, PlatformSearchKeywords {
    private static func clientSearchURL(keyword: String, limit: Int, type: Int, page: Int) -> String {
        QQMusicConstants.searchBaseURL + "?" + QQMusicHelpers.queryString([
            ("format", "json"), ("w", keyword), ("n", String(limit)),
            ("p", String(max(page, 1))), ("t", String(type)),
        ])
    }

    private func legacySearchSongs(keyword: String, limit: Int, offset: Int) async throws -> [ProviderSong] {
        let pageSize = max(limit, 1)
        let page = max(offset, 0) / pageSize + 1
        let json = try await client.httpGet(
            Self.clientSearchURL(keyword: keyword, limit: pageSize, type: 0, page: page),
            referer: "https://y.qq.com/portal/player.html"
        )
        let list = ((json["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
        return list.compactMap { item -> ProviderSong? in
            guard let songID = QQMusicHelpers.optionalInt(item["songid"]),
                  let songMid = item["songmid"] as? String, !songMid.isEmpty else { return nil }
            let singers = item["singer"] as? [[String: Any]] ?? []
            let artists = singers.map { QQMusicHelpers.str($0["name"]) }.filter { !$0.isEmpty }.joined(separator: " / ")
            let albumMid = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["albummid"], item["albumMID"]))
            let pay = item["pay"] as? [String: Any] ?? [:]
            let fee = QQMusicHelpers.int(QQMusicHelpers.firstDefined(item["fee"], pay["pay_play"], pay["payplay"]))
            let file = item["file"] as? [String: Any] ?? [:]
            let mediaMid = QQMusicHelpers.str(QQMusicHelpers.firstDefined(file["media_mid"], item["strMediaMid"], item["media_mid"]))
            return ProviderSong(
                id: songID,
                name: QQMusicHelpers.str(item["songname"]),
                artists: artists,
                album: QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["albumname"], item["albumName"])),
                coverURL: QQMusicHelpers.photoURL(mid: albumMid),
                duration: TimeInterval(QQMusicHelpers.int(item["interval"])),
                source: .qq,
                qqMid: songMid,
                qqMediaMid: mediaMid.isEmpty ? nil : mediaMid,
                fee: fee
            )
        }
    }

    private func legacySearchArtists(keyword: String, limit: Int) async -> [ProviderArtist] {
        if let json = try? await client.musicu([
            "comm": ["ct": 19, "cv": 1859, "uin": "0", "format": "json"],
            "req_1": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicDesktop",
                "param": ["query": keyword, "num_per_page": limit, "page_num": 1, "search_type": 1, "grp": 1],
            ],
        ]) {
            let list = QQMusicHelpers.nestedArray(json, path: ["req_1", "data", "body", "singer", "list"])
            let out: [ProviderArtist] = list.compactMap { item in
                let name = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["singerName"], item["name"], item["title"]))
                guard !name.isEmpty else { return nil }
                let mid = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["singerMID"], item["mid"]))
                let id = !mid.isEmpty ? mid : "qq-\(QQMusicHelpers.int(QQMusicHelpers.firstDefined(item["singerID"], item["id"])))-\(name)"
                return ProviderArtist(id: id, name: name, coverURL: QQMusicHelpers.singerPhotoURL(mid: mid), source: .qq)
            }
            if !out.isEmpty { return out }
        }
        if let json = try? await client.httpGet(
            "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?format=json&s_from=pc_header&type=1&key=\(QQMusicHelpers.percentEncode(keyword))"
        ) {
            let list = ((json["data"] as? [String: Any])?["singer"] as? [String: Any])?["itemlist"] as? [[String: Any]] ?? []
            let out: [ProviderArtist] = list.prefix(limit).compactMap { item in
                let name = QQMusicHelpers.str(item["name"])
                guard !name.isEmpty else { return nil }
                let mid = QQMusicHelpers.str(item["mid"])
                let id = !mid.isEmpty ? mid : "qq-\(QQMusicHelpers.str(item["id"]))-\(name)"
                let cover = QQMusicHelpers.normalizedImageURL(item["pic"]) ?? QQMusicHelpers.singerPhotoURL(mid: mid)
                return ProviderArtist(id: id, name: name, coverURL: cover, source: .qq)
            }
            if !out.isEmpty { return out }
        }
        return []
    }

    private func legacySearchAlbums(keyword: String, limit: Int) async -> [ProviderAlbum] {
        func parse(_ items: [[String: Any]]) -> [ProviderAlbum] {
            items.compactMap { item in
                let name = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["name"], item["albumname"], item["albumName"]))
                guard !name.isEmpty else { return nil }
                let mid = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["mid"], item["albummid"], item["albumMID"]))
                let singers = item["singer"] as? [[String: Any]] ?? []
                let joined = singers.map { QQMusicHelpers.str($0["name"]) }.filter { !$0.isEmpty }.joined(separator: " / ")
                let artistName = joined.isEmpty ? QQMusicHelpers.str(item["singerName"]) : joined
                let id = !mid.isEmpty ? mid : "qq-album-\(QQMusicHelpers.int(item["id"]))-\(name)"
                return ProviderAlbum(
                    id: id, name: name, artistName: artistName,
                    coverURL: QQMusicHelpers.photoURL(mid: mid),
                    source: .qq,
                    trackCount: QQMusicHelpers.optionalInt(item["total"])
                )
            }
        }
        if let json = try? await client.httpGet(
            Self.clientSearchURL(keyword: keyword, limit: limit, type: 8, page: 1),
            referer: "https://y.qq.com/portal/player.html"
        ) {
            let list = ((json["data"] as? [String: Any])?["album"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
            if !list.isEmpty { return parse(list) }
        }
        if let json = try? await client.musicu([
            "comm": ["ct": 19, "cv": 1859, "uin": "0", "format": "json"],
            "req_1": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicDesktop",
                "param": ["query": keyword, "num_per_page": limit, "page_num": 1, "search_type": 2, "grp": 1],
            ],
        ]) {
            let list = QQMusicHelpers.nestedArray(json, path: ["req_1", "data", "body", "album", "list"])
            if !list.isEmpty { return parse(list) }
        }
        return []
    }

    private func catalogSearchRaw(keyword: String, kind: SearchKind, limit: Int, offset: Int) async throws -> (rows: [[String: Any]], total: Int?) {
        let (listKey, searchType): (String, Int)
        switch kind {
        case .songs: (listKey, searchType) = ("item_song", 0)
        case .artists: (listKey, searchType) = ("singer", 1)
        case .albums: (listKey, searchType) = ("item_album", 2)
        case .playlists: (listKey, searchType) = ("item_songlist", 3)
        }
        let pageSize = min(max(limit, 20), 50)
        var start = max(offset, 0) % pageSize
        var next = max(offset, 0) / pageSize + 1
        var items: [[String: Any]] = []
        var total: Int?
        let cred = client.collectionCredential()

        while items.count < limit {
            var params: [String: Any] = [
                "search_id": QQMusicHelpers.searchID(),
                "remoteplace": "search.android.keyboard",
                "query": keyword,
                "search_type": searchType,
                "num_per_page": pageSize,
                "page_num": next,
                "highlight": 0,
                "nqc_flag": 0,
                "page_id": 1,
                "grp": 1,
            ]
            let data: [String: Any]
            if let cred {
                data = try await client.collectionOperation(
                    module: "music.search.SearchCgiService",
                    method: "DoSearchForQQMusicLite",
                    params: params,
                    cred: cred
                )
            } else {
                if kind == .songs { params["search_type"] = 7 }
                let json = try await client.musicu([
                    "comm": [
                        "ct": 11, "cv": "1003006", "v": "1003006", "tmeAppID": "qqmusiclight",
                        "nettype": "NETWORK_WIFI", "udid": "0", "uid": "0",
                    ],
                    "req_0": [
                        "module": "music.search.SearchCgiService",
                        "method": "DoSearchForQQMusicLite",
                        "param": params,
                    ],
                ], cookie: "tmeLoginType=-1", timeout: 6, ua: "okhttp/3.14.9")
                guard QQMusicHelpers.optionalInt(json["code"]) == 0,
                      let block = json["req_0"] as? [String: Any],
                      QQMusicHelpers.optionalInt(block["code"]) == 0,
                      let blockData = block["data"] as? [String: Any] else {
                    throw QQMusicRPCError.invalidResponse("QQ Music catalog search")
                }
                data = blockData
            }
            guard let body = data["body"] as? [String: Any],
                  let rows = body[listKey] as? [[String: Any]],
                  let meta = data["meta"] as? [String: Any] else {
                throw QQMusicRPCError.invalidResponse("QQ Music catalog search")
            }
            total = QQMusicHelpers.int(meta["sum"])
            if start < rows.count {
                items.append(contentsOf: rows[start...])
            }
            let nextPage = QQMusicHelpers.int(meta["nextpage"])
            if nextPage <= next || rows.isEmpty { break }
            start = 0
            next = nextPage
        }
        return (Array(items.prefix(limit)), total)
    }

    func search(_ keyword: String, kind: SearchKind, limit: Int, offset: Int) async throws -> SearchPage {
        let store = PlatformCatalogStore.shared
        switch kind {
        case .songs:
            do {
                let (rows, total) = try await catalogSearchRaw(keyword: keyword, kind: .songs, limit: limit, offset: offset)
                let songs = rows.compactMap { QQMusicHelpers.mapSong($0) }
                let tracks = try store.tracks(songs)
                return SearchPage(songs: tracks, albums: nil, artists: nil, playlists: nil,
                                  songCount: total, albumCount: nil, artistCount: nil, playlistCount: nil)
            } catch {
                let songs = try await legacySearchSongs(keyword: keyword, limit: limit, offset: offset)
                let tracks = try store.tracks(songs)
                return SearchPage(songs: tracks, albums: nil, artists: nil, playlists: nil,
                                  songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
            }
        case .artists:
            do {
                let (rows, total) = try await catalogSearchRaw(keyword: keyword, kind: .artists, limit: limit, offset: offset)
                let mapped: [ProviderArtist] = rows.compactMap { r in
                    let mid = QQMusicHelpers.str(r["singerMID"])
                    let name = QQMusicHelpers.str(r["singerName"])
                    guard !mid.isEmpty, !name.isEmpty else { return nil }
                    let cover = QQMusicHelpers.normalizedImageURL(r["singerPic"]) ?? QQMusicHelpers.singerPhotoURL(mid: mid)
                    return ProviderArtist(id: mid, name: name, coverURL: cover, source: .qq)
                }
                let artists = try store.registerSearchArtists(mapped, provider: .qq)
                return SearchPage(songs: nil, albums: nil, artists: artists, playlists: nil,
                                  songCount: nil, albumCount: nil, artistCount: total, playlistCount: nil)
            } catch {
                let all = await legacySearchArtists(keyword: keyword, limit: limit + offset)
                let slice = Array(all.dropFirst(min(offset, all.count)).prefix(limit))
                let artists = try store.registerSearchArtists(slice, provider: .qq)
                return SearchPage(songs: nil, albums: nil, artists: artists, playlists: nil,
                                  songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
            }
        case .albums:
            do {
                let (rows, total) = try await catalogSearchRaw(keyword: keyword, kind: .albums, limit: limit, offset: offset)
                let mapped: [ProviderAlbum] = rows.compactMap { r in
                    let mid = QQMusicHelpers.str(r["albummid"])
                    let name = QQMusicHelpers.str(r["name"])
                    guard !mid.isEmpty, !name.isEmpty else { return nil }
                    let cover = QQMusicHelpers.normalizedImageURL(r["pic"]) ?? QQMusicHelpers.photoURL(mid: mid)
                    return ProviderAlbum(
                        id: mid, name: name, artistName: QQMusicHelpers.str(r["singer"]),
                        coverURL: cover, source: .qq, trackCount: QQMusicHelpers.optionalInt(r["song_num"])
                    )
                }
                let albums = try store.registerSearchAlbums(mapped, provider: .qq)
                return SearchPage(songs: nil, albums: albums, artists: nil, playlists: nil,
                                  songCount: nil, albumCount: total, artistCount: nil, playlistCount: nil)
            } catch {
                let all = await legacySearchAlbums(keyword: keyword, limit: limit + offset)
                let slice = Array(all.dropFirst(min(offset, all.count)).prefix(limit))
                let albums = try store.registerSearchAlbums(slice, provider: .qq)
                return SearchPage(songs: nil, albums: albums, artists: nil, playlists: nil,
                                  songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
            }
        case .playlists:
            let (rows, total) = try await catalogSearchRaw(keyword: keyword, kind: .playlists, limit: limit, offset: offset)
            let playlists = try rows.compactMap(QQMusicHelpers.mapDissPlaylist).map {
                try store.playlist($0.playlist, owned: false, liked: $0.isLiked)
            }
            return SearchPage(songs: nil, albums: nil, artists: nil, playlists: playlists,
                              songCount: nil, albumCount: nil, artistCount: nil, playlistCount: total)
        }
    }

    func searchKeywords(for keyword: String, limit: Int) async throws -> [String] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if kw.isEmpty {
            let data = try await client.operation(
                module: "music.musicsearch.HotkeyService",
                method: "GetHotkeyForQQMusicMobile",
                param: [:]
            )
            let list = data["vec_hotkey"] as? [[String: Any]] ?? []
            return Array(list.map { QQMusicHelpers.str($0["query"]) }.filter { !$0.isEmpty }.prefix(limit))
        }
        let data = try await client.operation(
            module: "music.smartboxCgi.SmartBoxCgi",
            method: "GetSmartBoxResult",
            param: ["search_id": QQMusicHelpers.searchID(), "query": kw, "num_per_page": 0, "page_idx": 0]
        )
        let items = data["items"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        var out: [String] = []
        for r in items where QQMusicHelpers.optionalInt(r["type"]) == 0 {
            let hint = QQMusicHelpers.str(r["hint"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !hint.isEmpty, seen.insert(hint).inserted {
                out.append(hint)
                if out.count >= limit { break }
            }
        }
        return out
    }
}

// MARK: - Library, Liked Songs, Playlists & Mutations

extension QQMusicPlatform: PlatformLibrary, PlatformLikedSongs, PlatformPlaylistReading,
                           PlatformPlaylistEditing, PlatformFavorites, PlatformPlaylistSubscriptions,
                           PlatformAlbumCollection, PlatformArtistFollowing, PlatformArtistFollowState {
    private func libraryCredential() async -> QQCollectionCredential? {
        guard var cred = client.collectionCredential() else { return nil }
        if !cred.encryptedID.isEmpty { return cred }
        if let cached = client.cachedEncryptedID(for: cred.id) {
            cred.encryptedID = cached
            return cred
        }
        if let json = try? await client.httpGet(
            "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&ct=20&userid=0&reqfrom=1&reqtype=0&format=json",
            cookie: cred.cookie
        ) {
            let enc = QQMusicHelpers.str(((json["data"] as? [String: Any])?["creator"] as? [String: Any])?["encrypt_uin"])
            if QQMusicHelpers.int(json["code"]) == 0, !enc.isEmpty {
                cred.encryptedID = enc
                client.rememberEncryptedID(enc, for: cred.id)
            }
        }
        return cred
    }

    private func ownedPlaylistRows(cred: QQCollectionCredential) async throws -> [[String: Any]] {
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistBaseRead",
            method: "GetPlaylistByUin",
            params: ["uin": cred.id],
            cred: cred
        )
        guard let list = data["v_playlist"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music created playlists")
        }
        return list
    }

    private func ownedSongs(
        tid: Int,
        dirID: Int,
        limit: Int = 100_000,
        cred: QQCollectionCredential
    ) async throws -> (songs: [ProviderSong], credits: QQMusicHelpers.PlaylistCredits?) {
        var result: [ProviderSong] = []
        var seen = Set<String>()
        var offset = 0
        var credits: QQMusicHelpers.PlaylistCredits?
        while result.count < limit {
            let data = try await client.collectionOperation(
                module: "music.srfDissInfo.DissInfo",
                method: "CgiGetDiss",
                params: [
                    "disstid": tid, "dirid": dirID, "tag": true,
                    "song_begin": offset, "song_num": min(limit - result.count, 100),
                    "userinfo": true, "orderlist": true, "enc_host_uin": cred.encryptedID,
                ],
                cred: cred
            )
            guard let list = data["songlist"] as? [[String: Any]] else {
                throw QQMusicRPCError.invalidResponse("QQ Music owned playlist songs")
            }
            if offset == 0, let dirinfo = data["dirinfo"] as? [String: Any] {
                credits = QQMusicHelpers.playlistCredits(dirinfo)
            }
            let page = list.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
                .filter { seen.insert($0.platformHandle).inserted }
            result.append(contentsOf: page)
            offset += list.count
            if QQMusicHelpers.int(data["hasmore"]) != 1 { break }
            if page.isEmpty { throw QQMusicRPCError.invalidResponse("QQ Music repeated owned playlist page") }
        }
        return (Array(result.prefix(limit)), credits)
    }

    func userPlaylists() async throws -> [PlaylistSummary] {
        guard hasSession else { return [] }
        let uid = client.uin
        var playlists: [(pl: ProviderPlaylist, isLiked: Bool, isOwned: Bool)] = []
        var seen = Set<Int>()

        func append(_ item: [String: Any], owned: Bool) {
            guard let mapped = QQMusicHelpers.mapDissPlaylist(item),
                  !seen.contains(mapped.playlist.id) else { return }
            let text = mapped.playlist.name + " " + QQMusicHelpers.str(item["hostname"])
            if text.lowercased().contains("qzone") || text.contains("空间") || text.contains("背景音乐") { return }
            seen.insert(mapped.playlist.id)
            var pl = mapped.playlist
            pl.isOwned = owned
            if owned { pl.ownerID = uid }
            pl.isSubscribed = !owned
            playlists.append((pl, mapped.isLiked, owned))
        }

        let cred = await libraryCredential()
        if let cred, !cred.encryptedID.isEmpty {
            for row in try await ownedPlaylistRows(cred: cred) { append(row, owned: true) }
            var offset = 0
            for _ in 0..<100 {
                let data = try await client.collectionOperation(
                    module: "music.musicasset.PlaylistFavRead",
                    method: "CgiGetPlaylistFavInfo",
                    params: ["uin": cred.encryptedID, "offset": offset, "size": 100],
                    cred: cred
                )
                guard let list = data["v_list"] as? [[String: Any]] else {
                    throw QQMusicRPCError.invalidResponse("QQ Music favorite playlists")
                }
                let prev = playlists.count
                for row in list { append(row, owned: false) }
                offset += list.count
                if QQMusicHelpers.int(data["hasmore"]) != 1 || playlists.count == prev { break }
            }
        } else {
            if let cred {
                if let rows = try? await ownedPlaylistRows(cred: cred) {
                    for row in rows { append(row, owned: true) }
                }
            }
            let currentCookies = client.cookies
            let ck = QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: false)
            let fallbackCk = ck.isEmpty ? QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: true) : ck
            let candidates = QQMusicAuth.playlistIdentityCandidates(of: currentCookies).filter { !$0.isEmpty && $0 != "0" }

            for lu in candidates {
                let url = "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostUin=0&hostuin=\(lu)&sin=0&size=200&g_tk=\(client.gtk)&loginUin=\(lu)&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
                if let json = try? await client.httpGet(url, referer: "https://y.qq.com/portal/profile.html", cookie: fallbackCk) {
                    let list = ((json["data"] as? [String: Any])?["disslist"] as? [[String: Any]])
                        ?? (json["disslist"] as? [[String: Any]]) ?? []
                    if !list.isEmpty {
                        for row in list { append(row, owned: true) }
                        break
                    }
                }
            }
            for lu in candidates {
                let url = "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?ct=20&cid=205360956&userid=\(lu)&reqtype=3&sin=0&ein=80&g_tk=\(client.gtk)"
                if let json = try? await client.httpGet(url, referer: "https://y.qq.com/portal/profile.html", cookie: fallbackCk) {
                    let list = ((json["data"] as? [String: Any])?["cdlist"] as? [[String: Any]])
                        ?? (json["cdlist"] as? [[String: Any]]) ?? []
                    if !list.isEmpty {
                        for row in list { append(row, owned: false) }
                        break
                    }
                }
            }
        }

        if !seen.contains(QQMusicConstants.likedPlaylistID) {
            var liked = ProviderPlaylist(
                id: QQMusicConstants.likedPlaylistID,
                name: "我的喜欢",
                coverURL: URL(string: QQMusicConstants.likedCoverURL),
                trackCount: 0,
                source: .qq
            )
            liked.isOwned = true
            liked.isSubscribed = false
            liked.ownerID = uid
            playlists.insert((liked, true, true), at: 0)
        }

        playlists.sort { a, b in
            let fa = a.isLiked || a.pl.name.contains("我喜欢") || a.pl.name.contains("我的喜欢") || a.pl.name.contains("喜欢的音乐")
            let fb = b.isLiked || b.pl.name.contains("我喜欢") || b.pl.name.contains("我的喜欢") || b.pl.name.contains("喜欢的音乐")
            if fa != fb { return fa }
            return a.pl.name < b.pl.name
        }

        let store = PlatformCatalogStore.shared
        return try playlists.map { entry in
            try store.playlist(entry.pl, owned: entry.isOwned, liked: entry.isLiked)
        }
    }

    private func favoriteProviderSongs() async throws -> [ProviderSong] {
        guard hasSession else { return [] }
        if let cred = await libraryCredential(), !cred.encryptedID.isEmpty {
            return try await ownedSongs(tid: 0, dirID: 201, limit: 100_000, cred: cred).songs
        }
        let ck = QQMusicAuth.cookieHeader(from: client.cookies, includeCompatUIN: true)
        if let fav = try? await client.httpGet(
            "https://c.y.qq.com/splcloud/fcgi-bin/fcg_musiclist_getmyfav.fcg?dirid=201&dirinfo=1&g_tk=\(client.gtk)&format=json&utf8=1",
            referer: "https://y.qq.com/n/yqq/playlist",
            cookie: ck
        ) {
            let dataDict = fav["data"] as? [String: Any]
            let mapVal = QQMusicHelpers.firstDefined(fav["map"], fav["mapid"], fav["id"], dataDict?["map"], dataDict?["mapid"], dataDict?["id"])
            let mapid: Int
            if let dict = mapVal as? [String: Any] {
                let d201 = QQMusicHelpers.int(dict["201"])
                mapid = d201 > 0 ? d201 : (dict.values.map(QQMusicHelpers.int).first(where: { $0 > 0 }) ?? 0)
            } else {
                mapid = QQMusicHelpers.int(mapVal)
            }
            if mapid > 0 {
                return try await playlistSongs(listID: mapid, ownedDirID: 0).songs
            }
        }
        return []
    }

    func likedSongs() async throws -> [Track] {
        let songs = try await favoriteProviderSongs()
        return try PlatformCatalogStore.shared.tracks(songs)
    }

    func likedSongs(among playlists: [PlaylistSummary]) async throws -> [Track] {
        try await likedSongs()
    }

    private func playlistSongs(listID: Int, ownedDirID: Int) async throws -> (songs: [ProviderSong], credits: QQMusicHelpers.PlaylistCredits?) {
        if listID == QQMusicConstants.likedPlaylistID {
            return (try await favoriteProviderSongs(), nil)
        }
        if ownedDirID >= 1 && ownedDirID < 200,
           let cred = await libraryCredential(), !cred.encryptedID.isEmpty {
            return try await ownedSongs(tid: listID, dirID: ownedDirID, limit: 100_000, cred: cred)
        }

        let currentCookies = client.cookies
        let ck = hasSession ? QQMusicAuth.cookieHeader(from: currentCookies, includeCompatUIN: false) : nil
        let loginUins = hasSession ? QQMusicAuth.playlistIdentityCandidates(of: currentCookies) : ["0"]
        let pageSize = 300
        var first: [ProviderSong] = []
        var credits: QQMusicHelpers.PlaylistCredits?

        for lu in loginUins {
            let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(listID)&loginUin=\(lu)&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            if let json = try? await client.httpGet(url, referer: "https://y.qq.com/n/yqq/playlist", cookie: ck),
               let cdlist = json["cdlist"] as? [[String: Any]],
               let firstCD = cdlist.first,
               let list = firstCD["songlist"] as? [[String: Any]], !list.isEmpty {
                let mapped = list.prefix(pageSize).compactMap { item in
                    QQMusicHelpers.mapSong((item["track_info"] as? [String: Any]) ?? item)
                }
                if !mapped.isEmpty {
                    first = mapped
                    credits = QQMusicHelpers.playlistCredits(firstCD)
                    break
                }
            }
        }

        if first.isEmpty {
            for lu in loginUins {
                if let json = try? await client.musicu([
                    "comm": ["ct": 24, "cv": 0, "uin": QQMusicHelpers.int(lu), "g_tk": client.gtk, "platform": "yqq"],
                    "req_1": [
                        "module": "music.playlist.PlayListDataServer",
                        "method": "GetPlaylistDetail",
                        "param": ["id": listID, "uin": QQMusicHelpers.int(lu), "song_begin": 0, "song_num": pageSize],
                    ],
                ], cookie: ck) {
                    let list = QQMusicHelpers.nestedArray(json, path: ["req_1", "data", "songlist"])
                    let mapped = list.prefix(pageSize).compactMap { item in
                        QQMusicHelpers.mapSong((item["track_info"] as? [String: Any]) ?? item)
                    }
                    if !mapped.isEmpty {
                        first = mapped
                        break
                    }
                }
            }
        }

        if first.count < pageSize { return (first, credits) }
        var songs = first
        var seen = Set(first.map(\.platformHandle))
        var begin = first.count
        let lu = loginUins.first ?? "0"
        while true {
            let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=\(listID)&loginUin=\(lu)&hostUin=0&song_begin=\(begin)&song_num=\(pageSize)&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            guard let json = try? await client.httpGet(url, referer: "https://y.qq.com/n/yqq/playlist", cookie: ck),
                  let cdlist = json["cdlist"] as? [[String: Any]],
                  let list = cdlist.first?["songlist"] as? [[String: Any]], !list.isEmpty else { break }
            let fresh = list.compactMap { QQMusicHelpers.mapSong(($0["track_info"] as? [String: Any]) ?? $0) }
                .filter { seen.insert($0.platformHandle).inserted }
            songs.append(contentsOf: fresh)
            if list.count < pageSize || fresh.isEmpty { break }
            begin += list.count
        }
        return (songs, credits)
    }

    private func fetchPlaylistSubscribedOptional(tid: Int, cred: QQCollectionCredential?) async -> Bool? {
        guard let cred else { return nil }
        return try? await fanStatus(kind: "Playlist", method: "IsPlaylistFan", id: String(tid), fields: ["v_tid": [tid]], cred: cred)
    }

    func loadPlaylist(_ item: ProviderPlaylist, id: Int) async throws -> PlatformPlaylistContent {
        let isRadio = item.qq?.isRadio == true
        let isChart = PlatformCatalogStore.shared.catalog.charts.contains(id)
        let isLiked = item.id == QQMusicConstants.likedPlaylistID
        let shouldCheckSub = hasSession && !isChart && !isRadio && item.id > 0 && item.isOwned != true
        let subCred = shouldCheckSub ? client.collectionCredential() : nil

        async let subscribedTask = fetchPlaylistSubscribedOptional(tid: item.id, cred: subCred)

        let songs: [ProviderSong]
        var credits: QQMusicHelpers.PlaylistCredits?

        if isRadio {
            songs = try await radioSongs(id: item.id)
        } else if isChart {
            songs = try await topListSongs(topid: item.id, limit: 100)
        } else {
            let dirID = item.ownerID == client.uin ? (item.qq?.directoryID ?? 0) : 0
            let loaded = try await playlistSongs(listID: item.id, ownedDirID: dirID)
            songs = loaded.songs
            credits = loaded.credits
        }

        var updated = item
        if let sub = await subscribedTask {
            updated.isSubscribed = sub
        }
        return PlatformPlaylistContent(
            playlist: updated,
            songs: songs,
            isOwned: isLiked || item.isOwned == true,
            isLiked: isLiked,
            isChart: isChart,
            description: credits?.description
        )
    }

    // MARK: - Collection Mutation Helpers

    private func checkCollectionResult(_ data: [String: Any], key: String = "result", failedKeys: [String] = []) throws {
        guard let code = QQMusicHelpers.optionalInt(data[key]) else {
            throw QQMusicRPCError.invalidResponse("QQ Music collection result")
        }
        if code != 0 {
            throw QQMusicRPCError.server("QQ 音乐收藏失败（\(code)）", code: code)
        }
        for fk in failedKeys {
            guard let list = data[fk] as? [Any] else {
                throw QQMusicRPCError.invalidResponse("QQ Music collection result")
            }
            if !list.isEmpty {
                throw QQMusicRPCError.server("QQ 音乐拒绝修改该收藏")
            }
        }
    }

    private func confirmCollection(target: Bool, state: () async throws -> Bool) async throws {
        for delay in [0, 250, 750] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            do {
                if try await state() == target { return }
            } catch {
                if delay == 750 { throw error }
            }
        }
        throw QQMusicRPCError.server("QQ 音乐尚未确认收藏变更，请刷新后查看")
    }

    private func mutateCollection(target: Bool, state: () async throws -> Bool, write: () async throws -> Void) async throws {
        if try await state() == target { return }
        do {
            try await write()
        } catch let error as URLError {
            _ = error
            try await confirmCollection(target: target, state: state)
            return
        } catch ProviderRequestError.network {
            try await confirmCollection(target: target, state: state)
            return
        } catch QQMusicRPCError.invalidResponse {
            try await confirmCollection(target: target, state: state)
            return
        }
        try await confirmCollection(target: target, state: state)
    }

    private func fanStatus(kind: String, method: String, id: String, fields: [String: Any], cred: QQCollectionCredential) async throws -> Bool {
        let data = try await client.collectionOperation(
            module: "music.musicasset.\(kind)FavRead",
            method: method,
            params: fields,
            cred: cred
        )
        guard let map = data["m_fan"] as? [String: Any], let val = map[id] as? Bool else {
            throw QQMusicRPCError.invalidResponse("QQ Music \(method) status")
        }
        return val
    }

    private func ownedPlaylistDirectory(tid: Int, cred: QQCollectionCredential) async throws -> Int {
        let rows = try await ownedPlaylistRows(cred: cred).filter { QQMusicHelpers.int($0["tid"]) == tid }
        let row = rows.first
        let dirID = QQMusicHelpers.int(row?["dirId"])
        let dirType = QQMusicHelpers.optionalInt(row?["dirType"]) ?? 0
        guard rows.count == 1, dirID >= 1, dirID < 200, dirType == 0 else {
            throw QQMusicRPCError.server("只能修改当前 QQ 音乐账号的自建歌单")
        }
        return dirID
    }

    func setLiked(_ song: ProviderSong, liked: Bool) async throws {
        let cred = try client.requireCollectionCredential()
        var songID = song.id
        if songID <= 0 {
            guard let mid = song.qq?.mid, !mid.isEmpty else {
                throw QQMusicRPCError.notFound("QQ 音乐歌曲缺少 songmid")
            }
            let detail = try await client.collectionOperation(
                module: "music.pf_song_detail_svr",
                method: "get_song_detail_yqq",
                params: ["song_type": 0, "song_mid": mid],
                cred: cred
            )
            let track = detail["track_info"] as? [String: Any]
            songID = QQMusicHelpers.str(track?["mid"]) == mid ? QQMusicHelpers.int(track?["id"]) : 0
        }
        guard songID > 0 else {
            throw QQMusicRPCError.server("QQ 音乐无法确认歌曲编号，请重新打开歌曲")
        }
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistDetailWrite",
            method: liked ? "AddSonglist" : "DelSonglist",
            params: ["dirId": 201, "v_songInfo": [["songId": songID, "songType": 0]]],
            cred: cred
        )
        try checkCollectionResult(data, key: "retCode")
    }

    func createPlaylist(name: String, isPrivate: Bool) async throws -> Int {
        let cred = try client.requireCollectionCredential()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw QQMusicRPCError.invalidArgument("QQ 音乐歌单名称须为 1 至 20 个字符，且不能包含换行或控制字符")
        }
        var params: [String: Any] = ["dirName": trimmed]
        if isPrivate { params["dirShow"] = 2 }
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistBaseWrite",
            method: "AddPlaylist",
            params: params,
            cred: cred
        )
        try checkCollectionResult(data, key: "retCode")
        let res = data["result"] as? [String: Any] ?? [:]
        let tid = QQMusicHelpers.int(res["tid"])
        let dirID = QQMusicHelpers.int(res["dirId"])
        guard tid > 0, dirID >= 1, dirID < 200 else {
            throw QQMusicRPCError.server("QQ 音乐尚未确认新歌单，请先刷新「我的歌单」")
        }
        for delay in [0, 250, 750] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            let rows = (try? await ownedPlaylistRows(cred: cred)) ?? []
            let matches = rows.filter { QQMusicHelpers.str($0["tid"]) == String(tid) }
            if matches.count == 1, let row = matches.first, QQMusicHelpers.int(row["dirId"]) == dirID,
               var pl = QQMusicHelpers.mapDissPlaylist(row)?.playlist {
                pl.isOwned = true
                pl.isSubscribed = false
                pl.ownerID = client.uin
                return try PlatformCatalogStore.shared.playlist(pl, owned: true).id
            }
        }
        throw QQMusicRPCError.server("QQ 音乐尚未确认新歌单，请先刷新「我的歌单」")
    }

    func deletePlaylist(id: Int) async throws {
        let cred = try client.requireCollectionCredential()
        let item = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let tid = item.id
        let dirID = try await ownedPlaylistDirectory(tid: tid, cred: cred)
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistBaseWrite",
            method: "DelPlaylist",
            params: ["dirId": dirID],
            cred: cred
        )
        try checkCollectionResult(data, key: "retCode")
        try await confirmCollection(target: true) {
            !(try await self.ownedPlaylistRows(cred: cred)).contains {
                QQMusicHelpers.int($0["tid"]) == tid || QQMusicHelpers.int($0["dirId"]) == dirID
            }
        }
    }

    func renamePlaylist(id: Int, name: String) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw QQMusicRPCError.invalidArgument("QQ 音乐歌单名称须为 1 至 20 个字符，且不能包含换行或控制字符")
        }
        let cred = try client.requireCollectionCredential()
        let item = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let dirID = try await ownedPlaylistDirectory(tid: item.id, cred: cred)

        func readMeta() async throws -> (title: String, desc: String, cover: String, visibility: Int, tags: [Int]) {
            let data = try await client.collectionOperation(
                module: "music.srfDissInfo.aiDissInfo",
                method: "uniform_get_Dissinfo",
                params: ["dirid": dirID, "optype": 3, "tag": 1, "userinfo": 0, "pic_dpi": 300],
                cred: cred
            )
            guard let info = data["dirinfo"] as? [String: Any],
                  QQMusicHelpers.int(info["dirid"]) == dirID,
                  let title = info["title"] as? String else {
                throw QQMusicRPCError.invalidResponse("QQ Music playlist metadata")
            }
            let tags = (info["tag"] as? [[String: Any]] ?? []).map { QQMusicHelpers.int($0["id"]) }.filter { $0 > 0 }
            let visibility = QQMusicHelpers.int(info["dir_show"])
            return (title, QQMusicHelpers.str(info["desc"]), QQMusicHelpers.str(info["picurl"]), visibility > 0 ? visibility : 1, tags)
        }

        let before = try await readMeta()
        if before.title == trimmed { return trimmed }
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistBaseWrite",
            method: "EditPlaylist",
            params: [
                "dirId": dirID, "mask": 95, "dirNewName": trimmed, "dirNewDesc": before.desc,
                "dirNewPicUrl": before.cover, "dirNewPicUrl2": "",
                "dirNewtaglist": before.tags.map(String.init).joined(separator: ","),
                "dirShow": before.visibility,
            ],
            cred: cred
        )
        try checkCollectionResult(data, key: "retCode")
        try await confirmCollection(target: true) { (try await readMeta()).title == trimmed }
        PlatformCatalogStore.shared.catalog.playlists[id]?.name = trimmed
        PlatformCatalogStore.shared.persist()
        return trimmed
    }

    func updatePlaylistTracks(id: Int, trackIDs: [Int], adding: Bool) async throws {
        let store = PlatformCatalogStore.shared
        let item = try store.catalogPlaylist(id)
        let songs = try trackIDs.map { try store.song($0) }
        if item.id == QQMusicConstants.likedPlaylistID && !adding && songs.count == 1, let only = songs.first {
            try await setLiked(only, liked: false)
            return
        }
        let cred = try client.requireCollectionCredential()
        var songIDs: [Int] = []
        for song in songs {
            if song.id > 0 {
                songIDs.append(song.id)
            } else if let mid = song.qq?.mid, !mid.isEmpty {
                if let detail = try? await client.collectionOperation(
                    module: "music.pf_song_detail_svr",
                    method: "get_song_detail_yqq",
                    params: ["song_type": 0, "song_mid": mid],
                    cred: cred
                ),
                   let track = detail["track_info"] as? [String: Any] {
                    let sid = QQMusicHelpers.int(track["id"])
                    if sid > 0 { songIDs.append(sid) }
                }
            }
        }
        guard !songIDs.isEmpty else {
            throw QQMusicRPCError.notFound("QQ 音乐歌曲缺少数字 songId")
        }
        let dirID = item.id == QQMusicConstants.likedPlaylistID ? 201 : try await ownedPlaylistDirectory(tid: item.id, cred: cred)
        let data = try await client.collectionOperation(
            module: "music.musicasset.PlaylistDetailWrite",
            method: adding ? "AddSonglist" : "DelSonglist",
            params: ["dirId": dirID, "v_songInfo": songIDs.map { ["songId": $0, "songType": 0] }],
            cred: cred
        )
        try checkCollectionResult(data, key: "retCode")
    }

    func setPlaylistSubscribed(id: Int, subscribed: Bool) async throws {
        let cred = try client.requireCollectionCredential()
        let item = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let tid = item.id
        try await mutateCollection(
            target: subscribed,
            state: { try await self.fanStatus(kind: "Playlist", method: "IsPlaylistFan", id: String(tid), fields: ["v_tid": [tid]], cred: cred) },
            write: {
                let data = try await self.client.collectionOperation(
                    module: "music.musicasset.PlaylistFavWrite",
                    method: subscribed ? "FavPlaylist" : "CancelFavPlaylist",
                    params: ["uin": cred.id, "v_playlistId": [tid]],
                    cred: cred
                )
                try self.checkCollectionResult(data, key: "result", failedKeys: ["v_failedPlaylistId"])
            }
        )
    }

    func canSubscribe(to detail: PlaylistDetail) -> Bool {
        guard detail.specialType != 5 else { return false }
        let store = PlatformCatalogStore.shared
        if store.catalog.charts.contains(detail.id) { return false }
        if store.catalog.playlists[detail.id]?.qq?.isRadio == true { return false }
        if store.catalog.playlists[detail.id]?.isOwned == true { return false }
        return true
    }

    // MARK: - Album Collection & Artist Following

    func savedAlbums() async throws -> [AlbumSummary] {
        var cred = try client.requireCollectionCredential()
        var albums: [ProviderAlbum] = []
        var seen = Set<String>()
        var offset = 0
        var renewedOnce = false
        for _ in 0..<100 {
            let url = "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?ct=20&cid=205360956&userid=\(cred.id)&reqtype=2&sin=\(offset)&ein=\(offset + 99)&format=json"
            var json = try await client.httpGet(url, cookie: cred.cookie)
            var code = QQMusicHelpers.int(json["code"])
            if QQMusicConstants.expiredCodes.contains(code), !renewedOnce {
                renewedOnce = true
                if await client.renewCredential(force: true),
                   let fresh = client.collectionCredential(),
                   fresh.id == cred.id, fresh.key != cred.key {
                    cred = fresh
                    json = try await client.httpGet(url, cookie: cred.cookie)
                    code = QQMusicHelpers.int(json["code"])
                }
            }
            if QQMusicConstants.expiredCodes.contains(code) {
                throw QQMusicRPCError.authRequired("QQ 音乐登录已过期，请重新扫码登录", code: code)
            }
            try checkCollectionResult(json, key: "code")
            guard let data = json["data"] as? [String: Any],
                  let rows = data["albumlist"] as? [[String: Any]] else {
                throw QQMusicRPCError.invalidResponse("QQ Music favorite albums")
            }
            let prev = albums.count
            for r in rows {
                let mid = QQMusicHelpers.str(QQMusicHelpers.firstDefined(r["albummid"], r["albumMid"], r["mid"]))
                let name = QQMusicHelpers.str(QQMusicHelpers.firstDefined(r["albumname"], r["albumName"], r["title"], r["name"]))
                guard !mid.isEmpty, !name.isEmpty, seen.insert(mid).inserted else { continue }
                let singers = (r["singers"] as? [[String: Any]]) ?? (r["singer"] as? [[String: Any]]) ?? []
                let joined = singers.map { QQMusicHelpers.str(QQMusicHelpers.firstDefined($0["name"], $0["singername"])) }
                    .filter { !$0.isEmpty }.joined(separator: " / ")
                let artist = joined.isEmpty ? QQMusicHelpers.str(r["singername"]) : joined
                let cnt = QQMusicHelpers.int(r["songnum"])
                albums.append(ProviderAlbum(
                    id: mid, name: name, artistName: artist,
                    coverURL: QQMusicHelpers.photoURL(mid: mid, size: "500x500"),
                    source: .qq, trackCount: cnt > 0 ? cnt : nil
                ))
            }
            offset += rows.count
            if albums.count == prev || (QQMusicHelpers.int(data["has_more"]) != 1 && offset >= QQMusicHelpers.int(data["totalalbum"])) {
                break
            }
        }
        return try PlatformCatalogStore.shared.registerProviderAlbums(albums, provider: .qq)
    }

    func isAlbumSaved(id: Int) async throws -> Bool? {
        let cred = try client.requireCollectionCredential()
        let album = try PlatformCatalogStore.shared.catalogAlbum(id, on: .qq)
        let mid = QQMusicHelpers.normalizedAlbumMID(album.id)
        let owner: Any = (Int64(cred.id) ?? 0) <= 9_007_199_254_740_991 ? (Int(cred.id) ?? 0) : cred.id
        return try await fanStatus(kind: "Album", method: "IsAlbumFan", id: mid, fields: ["uin": owner, "v_albumMid": [mid]], cred: cred)
    }

    func setAlbumSaved(id: Int, saved: Bool) async throws {
        let cred = try client.requireCollectionCredential()
        let album = try PlatformCatalogStore.shared.catalogAlbum(id, on: .qq)
        let mid = QQMusicHelpers.normalizedAlbumMID(album.id)
        let owner: Any = (Int64(cred.id) ?? 0) <= 9_007_199_254_740_991 ? (Int(cred.id) ?? 0) : cred.id
        try await mutateCollection(
            target: saved,
            state: { try await self.fanStatus(kind: "Album", method: "IsAlbumFan", id: mid, fields: ["uin": owner, "v_albumMid": [mid]], cred: cred) },
            write: {
                let data = try await self.client.collectionOperation(
                    module: "music.musicasset.AlbumFavWrite",
                    method: saved ? "FavAlbum" : "CancelFavAlbum",
                    params: ["uin": cred.id, "v_albumMid": [mid]],
                    cred: cred
                )
                try self.checkCollectionResult(data, key: "result", failedKeys: ["v_failedAlbumId", "v_failedAlbumMid"])
            }
        )
    }

    func followedArtists() async throws -> [ArtistSummary] {
        let authCred = try client.requireCollectionCredential()
        let cred = (await libraryCredential()) ?? authCred
        var out: [ProviderArtist] = []
        var seen = Set<String>()
        var offset = 0
        for _ in 0..<100 {
            let data = try await client.collectionOperation(
                module: "music.concern.RelationList",
                method: "GetFollowSingerList",
                params: ["HostUin": cred.encryptedID, "From": offset, "Size": 100],
                cred: cred
            )
            guard let list = data["List"] as? [[String: Any]] else {
                throw QQMusicRPCError.invalidResponse("QQ Music followed singers")
            }
            let prev = out.count
            for item in list {
                let mid = QQMusicHelpers.str(item["MID"])
                guard !mid.isEmpty, seen.insert(mid).inserted else { continue }
                out.append(ProviderArtist(
                    id: mid, name: QQMusicHelpers.str(item["Name"]),
                    coverURL: QQMusicHelpers.singerPhotoURL(mid: mid), source: .qq
                ))
            }
            offset += list.count
            if out.count == prev || QQMusicHelpers.int(data["HasMore"]) != 1 { break }
        }
        return try PlatformCatalogStore.shared.registerFollowedArtists(out, provider: .qq)
    }

    private func resolvedSingerMID(mid: String, name: String) async throws -> String {
        if !mid.isEmpty && !mid.hasPrefix("qq-") { return mid }
        let cands = await legacySearchArtists(keyword: name, limit: 20)
        if let hit = cands.first(where: { $0.name == name && !$0.id.hasPrefix("qq-") && !$0.id.isEmpty }) {
            return hit.id
        }
        throw QQMusicRPCError.notFound("未取得歌手 MID，请重新搜索并打开歌手页面")
    }

    func isArtistFollowed(id: Int) async throws -> Bool {
        let cred = try client.requireCollectionCredential()
        let artist = try PlatformCatalogStore.shared.catalogArtist(id, on: .qq)
        let mid = try await resolvedSingerMID(mid: artist.id, name: artist.name)
        let data = try await client.webArtistCall(
            method: "cgi_qry_concern_status",
            params: ["vec_userinfo": [["userid": mid, "usertype": 1]], "opertype": 5, "encrypt_singerid": 1],
            cred: cred
        )
        guard let map = data["map_singer_status"] as? [String: Any] else {
            throw QQMusicRPCError.invalidResponse("QQ Music singer follow status")
        }
        return (map[mid] as? Bool) ?? (QQMusicHelpers.int(map[mid]) != 0)
    }

    func setArtistFollowed(id: Int, followed: Bool) async throws {
        let cred = try client.requireCollectionCredential()
        let artist = try PlatformCatalogStore.shared.catalogArtist(id, on: .qq)
        let mid = try await resolvedSingerMID(mid: artist.id, name: artist.name)
        func check() async throws -> Bool {
            let data = try await client.webArtistCall(
                method: "cgi_qry_concern_status",
                params: ["vec_userinfo": [["userid": mid, "usertype": 1]], "opertype": 5, "encrypt_singerid": 1],
                cred: cred
            )
            guard let map = data["map_singer_status"] as? [String: Any] else {
                throw QQMusicRPCError.invalidResponse("QQ Music singer follow status")
            }
            return (map[mid] as? Bool) ?? (QQMusicHelpers.int(map[mid]) != 0)
        }
        try await mutateCollection(target: followed, state: check) {
            _ = try await self.client.webArtistCall(
                method: "cgi_concern_user_v2",
                params: [
                    "opertype": followed ? 0 : 1, "source": 0,
                    "userinfo": ["userid": mid, "usertype": 1], "encrypt_singerid": 1,
                ],
                cred: cred
            )
        }
    }
}

// MARK: - Album & Artist Catalog Pages

extension QQMusicPlatform: PlatformAlbumReading, PlatformArtistReading, PlatformArtistAlbums {
    private static func albumLeadArtist(credit: String, songs: [ProviderSong]) -> ProviderArtist? {
        var credited: [ProviderArtist] = []
        for s in songs {
            for a in s.qq?.artists ?? [] where !a.id.isEmpty { credited.append(a) }
        }
        let names = credit.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for n in names {
            if let hit = credited.first(where: { $0.name.lowercased() == n.lowercased() }) {
                return hit
            }
        }
        var counts: [String: Int] = [:]
        var leads: [ProviderArtist] = []
        for s in songs {
            if let first = s.qq?.artists?.first, !first.id.isEmpty {
                leads.append(first)
                counts[first.id, default: 0] += 1
            }
        }
        let top = counts.values.max() ?? 0
        return leads.first { counts[$0.id] == top }
    }

    func album(id: Int) async throws -> AlbumDetailResponse {
        let store = PlatformCatalogStore.shared
        let item = try store.catalogAlbum(id, on: .qq)
        let cleanMid = QQMusicHelpers.normalizedAlbumMID(item.id)
        var songs: [ProviderSong] = []
        var seen = Set<String>()
        var begin = 0
        var publishTimeMS = item.releaseDateMS ?? 0

        while true {
            let data = try await client.operation(
                module: "music.musichallAlbum.AlbumSongList",
                method: "GetAlbumSongList",
                param: ["albumMid": cleanMid, "begin": begin, "num": 100, "order": 2]
            )
            guard let list = (data["songList"] as? [[String: Any]]) ?? (data["songlist"] as? [[String: Any]]) else {
                throw QQMusicRPCError.invalidResponse("Album song list")
            }
            if begin == 0 && publishTimeMS == 0 {
                let unwrapped = list.map { ($0["songInfo"] as? [String: Any]) ?? $0 }
                if let row = unwrapped.first(where: { $0["album"] is [String: Any] }),
                   let albumDict = row["album"] as? [String: Any] {
                    let rawDay = QQMusicHelpers.str(albumDict["time_public"]).isEmpty
                        ? QQMusicHelpers.str(row["time_public"])
                        : QQMusicHelpers.str(albumDict["time_public"])
                    let parts = rawDay.split(separator: "-").compactMap { Int($0) }
                    if parts.count == 3, parts[0] > 0 {
                        var comps = DateComponents()
                        comps.year = parts[0]; comps.month = parts[1]; comps.day = parts[2]
                        comps.timeZone = TimeZone(identifier: "Asia/Shanghai")
                        if let date = Calendar(identifier: .gregorian).date(from: comps) {
                            publishTimeMS = Int(date.timeIntervalSince1970 * 1000)
                        }
                    }
                }
            }
            let fresh = list.compactMap { QQMusicHelpers.mapSong(($0["songInfo"] as? [String: Any]) ?? $0) }
                .filter { seen.insert($0.platformHandle).inserted }
            songs.append(contentsOf: fresh)
            begin += list.count
            if list.count < 100 || fresh.isEmpty { break }
        }

        let tracks = try store.tracks(songs)
        let artistSummary: ArtistSummary?
        if let lead = Self.albumLeadArtist(credit: item.artistName, songs: songs) {
            let artistID = PlatformCatalogStore.identifier(provider: .qq, kind: "artist", value: lead.id)
            if store.catalog.artists[artistID] == nil {
                store.catalog.artists[artistID] = lead
                store.persist()
            }
            artistSummary = ArtistSummary(
                id: artistID,
                name: lead.name,
                picUrl: (lead.coverURL ?? QQMusicHelpers.singerPhotoURL(mid: lead.id))?.absoluteString
            )
        } else if !item.artistName.isEmpty {
            artistSummary = ArtistSummary(id: 0, name: item.artistName, picUrl: nil)
        } else {
            artistSummary = nil
        }
        let detail = AlbumDetail(
            id: id,
            name: item.name,
            picUrl: (item.coverURL ?? QQMusicHelpers.photoURL(mid: cleanMid))?.absoluteString,
            artist: artistSummary,
            publishTime: publishTimeMS,
            size: songs.count,
            subType: item.releaseType
        )
        return AlbumDetailResponse(album: detail, songs: tracks)
    }

    func artist(id: Int) async throws -> ArtistPage {
        let store = PlatformCatalogStore.shared
        let item = try store.catalogArtist(id, on: .qq)
        let mid = try await resolvedSingerMID(mid: item.id, name: item.name)

        async let profTask = fetchSingerDetailOptional(mid: mid)
        async let albumPageTask = fetchSingerAlbumCountOptional(mid: mid)

        var songCount = 0
        var songs: [ProviderSong] = []
        var seen = Set<String>()
        var begin = 0
        while songs.count < 120 {
            let count = min(100, 120 - songs.count)
            let data = try await client.operation(
                module: "musichall.song_list_server",
                method: "GetSingerSongList",
                param: ["singerMid": mid, "order": 1, "begin": begin, "num": count]
            )
            let totalNum = QQMusicHelpers.int(data["totalNum"])
            if totalNum > 0 { songCount = totalNum }
            guard let list = data["songList"] as? [[String: Any]] else {
                throw QQMusicRPCError.invalidResponse("Singer song list")
            }
            let fresh = list.compactMap { QQMusicHelpers.mapSong(($0["songInfo"] as? [String: Any]) ?? $0) }
                .filter { seen.insert($0.platformHandle).inserted }
            songs.append(contentsOf: fresh)
            begin += list.count
            if list.count < count || fresh.isEmpty { break }
        }

        let prof = await profTask
        let albumPage = await albumPageTask
        let row = (prof?["singer_list"] as? [[String: Any]])?.first
        let basic = (row?["basic_info"] as? [String: Any]).flatMap { QQMusicHelpers.str($0["singer_mid"]) == mid ? $0 : nil }
        let pic = row?["pic"] as? [String: Any]
        let extra = row?["ex_info"] as? [String: Any]

        let resolvedName = QQMusicHelpers.str(basic?["name"]).isEmpty ? item.name : QQMusicHelpers.str(basic?["name"])
        let cover = QQMusicHelpers.normalizedImageURL(pic?["pic"])
            ?? QQMusicHelpers.normalizedImageURL(pic?["big_black"])
            ?? item.coverURL
            ?? QQMusicHelpers.singerPhotoURL(mid: mid)
        let desc = QQMusicHelpers.str(extra?["desc"])
        let foreignName = QQMusicHelpers.str(extra?["foreign_name"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let albumCount = QQMusicHelpers.int(albumPage?["total"])

        let summary = ArtistSummary(
            id: id,
            name: resolvedName,
            picUrl: cover?.absoluteString,
            albumSize: albumCount,
            musicSize: songCount,
            briefDesc: desc.isEmpty ? nil : desc,
            alias: foreignName.isEmpty ? [] : [foreignName]
        )
        let tracks = try store.tracks(songs)
        return ArtistPage(artist: summary, hotSongs: tracks)
    }

    private func fetchSingerDetailOptional(mid: String) async -> [String: Any]? {
        try? await client.operation(
            module: "music.musichallSinger.SingerInfoInter",
            method: "GetSingerDetail",
            param: ["singer_mids": [mid], "pic": 1, "group_singer": 1, "wiki_singer": 1, "ex_singer": 1]
        )
    }

    private func fetchSingerAlbumCountOptional(mid: String) async -> [String: Any]? {
        try? await client.operation(
            module: "music.musichallAlbum.AlbumListServer",
            method: "GetAlbumList",
            param: ["singerMid": mid, "order": 1, "begin": 0, "num": 1]
        )
    }

    func artistAlbums(_ artist: ProviderArtist, limit: Int, offset: Int) async throws -> (albums: [ProviderAlbum], hasMore: Bool) {
        let mid = try await resolvedSingerMID(mid: artist.id, name: artist.name)
        let target = max(offset, 0) + max(limit, 1) + 1
        var result: [ProviderAlbum] = []
        var seen = Set<String>()
        var begin = 0
        while result.count < target {
            let count = min(80, target - result.count)
            let data = try await client.operation(
                module: "music.musichallAlbum.AlbumListServer",
                method: "GetAlbumList",
                param: ["singerMid": mid, "order": 1, "begin": begin, "num": count]
            )
            guard let list = data["albumList"] as? [[String: Any]] else {
                throw QQMusicRPCError.invalidResponse("Singer album list")
            }
            var added = 0
            for raw in list {
                let alb = (raw["albumInfo"] as? [String: Any]) ?? raw
                let id = QQMusicHelpers.str(QQMusicHelpers.firstDefined(alb["albumMid"], alb["albumMID"], alb["mid"]))
                let title = QQMusicHelpers.str(QQMusicHelpers.firstDefined(alb["albumName"], alb["name"]))
                guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
                let cnt = QQMusicHelpers.optionalInt(QQMusicHelpers.firstDefined(alb["totalNum"], alb["songnum"], alb["songNum"]))
                let releaseType = (alb["albumType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                result.append(ProviderAlbum(
                    id: id, name: title, artistName: artist.name,
                    coverURL: QQMusicHelpers.photoURL(mid: id),
                    source: .qq, trackCount: cnt, releaseType: releaseType
                ))
                added += 1
            }
            begin += list.count
            if list.count < count || added == 0 { break }
        }
        let slice = Array(result.dropFirst(min(offset, result.count)).prefix(limit))
        return (slice, result.count > offset + limit)
    }
}

// MARK: - Charts, Recommendations, Home, Explore & Browse

extension QQMusicPlatform: PlatformToplists, PlatformRecommendedPlaylists, PlatformDailySongs,
                           PlatformRecommendedSongs, PlatformPersonalFM, PlatformSimilarSongs,
                           PlatformSimilarArtists, PlatformNewAlbums, PlatformTopArtists,
                           PlatformHomeFeed, PlatformExplore, PlatformCategoryPlaylists {
    private static func isNonSongTopList(id: Int, name: String) -> Bool {
        if id == 201 || id == 75 { return true }
        let lower = name.lowercased()
        return lower.contains("mv") || name.contains("有声") || name.contains("电台")
    }

    func toplists() async throws -> [ProviderPlaylist] {
        let json = try await client.httpGet("https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg?format=json")
        let data = (json["data"] as? [String: Any]) ?? json
        let list = data["topList"] as? [[String: Any]] ?? []
        return list.compactMap { item -> ProviderPlaylist? in
            guard let id = QQMusicHelpers.optionalInt(item["id"]) else { return nil }
            let name = QQMusicHelpers.str(QQMusicHelpers.firstDefined(item["topTitle"], item["title"]))
            guard !Self.isNonSongTopList(id: id, name: name) else { return nil }
            return ProviderPlaylist(
                id: id, name: name,
                coverURL: QQMusicHelpers.normalizedImageURL(item["picUrl"]),
                trackCount: 0, source: .qq
            )
        }
    }

    private func topListSongs(topid: Int, limit: Int) async throws -> [ProviderSong] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?format=json&page=detail&type=top&topid=\(topid)&song_begin=0&song_num=\(limit)"
        let json = try await client.httpGet(url)
        let list = json["songlist"] as? [[String: Any]] ?? []
        return list.compactMap { QQMusicHelpers.mapSong(($0["data"] as? [String: Any]) ?? $0) }
    }

    func toplistPreview(id: Int) async throws -> ToplistPreview? {
        let item = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let payload = try await client.operation(
            module: "musicToplist.ToplistInfoServer",
            method: "GetDetail",
            param: ["topid": item.id, "offset": 0, "num": 10]
        )
        let ranks = (payload["data"] as? [String: Any])?["song"] as? [[String: Any]] ?? []
        let infos = payload["songInfoList"] as? [[String: Any]] ?? []
        var byID: [Int: ProviderSong] = [:]
        for raw in infos {
            if let s = QQMusicHelpers.mapSong(raw), s.id > 0, byID[s.id] == nil {
                byID[s.id] = s
            }
        }
        var entries: [(song: ProviderSong, prev: Int?, ratio: Double?)] = []
        for r in ranks {
            guard let song = byID[QQMusicHelpers.int(r["songId"])] else { continue }
            let mv = QQMusicHelpers.toplistMovement(r)
            entries.append((song, mv.previousRank, mv.growthRatio))
        }
        guard !entries.isEmpty else { return nil }
        let tracks = try PlatformCatalogStore.shared.tracks(entries.map(\.song))
        var prevRanks: [Int: Int] = [:]
        var growthRatios: [Int: Double] = [:]
        for (track, entry) in zip(tracks, entries) {
            if let p = entry.prev { prevRanks[track.id] = p }
            if let g = entry.ratio { growthRatios[track.id] = g }
        }
        return (tracks, prevRanks, growthRatios)
    }

    private func discoveryPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        let fields: [String: Any] = ["From": 0, "Size": min(60, limit)]
        let data: [String: Any]
        if let cred = client.collectionCredential() {
            data = try await client.collectionOperation(
                module: "music.playlist.PlaylistSquare",
                method: "GetRecommendFeed",
                params: fields,
                cred: cred
            )
        } else {
            data = try await client.operation(
                module: "music.playlist.PlaylistSquare",
                method: "GetRecommendFeed",
                param: fields
            )
        }
        let list = data["List"] as? [[String: Any]] ?? []
        return list.compactMap { QQMusicHelpers.mapFeedPlaylist($0["Playlist"] as? [String: Any])?.playlist }
    }

    private static let hotPlaylistRegex = try! NSRegularExpression(
        pattern: #""imgurl"\s*:\s*"([^"]+)".*?"dissname"\s*:\s*"([^"]*)".*?"listennum"\s*:\s*([0-9]+).*?"dissid"\s*:\s*([0-9]+)"#,
        options: [.dotMatchesLineSeparators]
    )

    private func hotPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        let lim = max(1, limit)
        if let html = try? await client.httpGetText("https://y.qq.com/", referer: "https://y.qq.com/") {
            let ns = html as NSString
            var out: [ProviderPlaylist] = []
            var seen = Set<Int>()
            for match in Self.hotPlaylistRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let id = Int(ns.substring(with: match.range(at: 4))) ?? 0
                let name = QQMusicHelpers.decodeJSONStringValue(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                guard id > 0, !name.isEmpty, seen.insert(id).inserted else { continue }
                let img = QQMusicHelpers.normalizedImageURL(QQMusicHelpers.decodeJSONStringValue(ns.substring(with: match.range(at: 1))))
                out.append(ProviderPlaylist(id: id, name: name, coverURL: img, trackCount: 0, source: .qq))
                if out.count >= lim { break }
            }
            if !out.isEmpty { return out }
        }
        let json = try await client.musicu([
            "comm": ["ct": 24, "cv": 0],
            "req_1": [
                "module": "music.srfDissInfo.RecommendPlaylist",
                "method": "GetRecommendPlaylist",
                "param": ["uin": 0, "lastDissid": 0, "songtype": 1, "scene": 0],
            ],
        ])
        let list = QQMusicHelpers.nestedArray(json, path: ["req_1", "data", "v_playlist"])
        return Array(list.compactMap { item -> ProviderPlaylist? in
            let id = QQMusicHelpers.int(QQMusicHelpers.firstDefined(item["tid"], item["id"]))
            guard id > 0 else { return nil }
            let cover = QQMusicHelpers.normalizedImageURL(item["cover"]) ?? QQMusicHelpers.normalizedImageURL(item["pic_url"])
            return ProviderPlaylist(
                id: id, name: QQMusicHelpers.str(item["title"]),
                coverURL: cover, trackCount: QQMusicHelpers.int(item["songnum"]), source: .qq
            )
        }.prefix(lim))
    }

    func recommendedPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        if let feed = try? await discoveryPlaylists(limit: limit), !feed.isEmpty {
            return feed
        }
        return try await hotPlaylists(limit: limit)
    }

    private func recommendSongsGuest(limit: Int = 30) async -> [ProviderSong] {
        let per = max(8, (limit + 2) / 3)
        let topIDs = [26, 27, 62]
        let batches = await withTaskGroup(of: (Int, [ProviderSong]).self) { group in
            for (idx, topid) in topIDs.enumerated() {
                group.addTask { @MainActor in
                    let list = (try? await self.topListSongs(topid: topid, limit: per)) ?? []
                    return (idx, list)
                }
            }
            var slots: [[ProviderSong]] = Array(repeating: [], count: topIDs.count)
            for await (idx, list) in group { slots[idx] = list }
            return slots
        }
        var songs: [ProviderSong] = []
        var seen = Set<String>()
        for batch in batches {
            for s in batch where seen.insert(s.platformHandle).inserted {
                songs.append(s)
            }
        }
        return Array(songs.prefix(limit))
    }

    private func guessYouLikeSongs(poolID: String? = nil) async throws -> [ProviderSong] {
        let cred = try client.requireCollectionCredential()
        let params: [String: Any] = poolID.map { ["id": 99, "num": 5, "ext": ["scene_id": $0]] }
            ?? ["id": 99, "firstplay": 1, "num": 15]
        let data = try await client.collectionOperation(
            module: "music.radioProxy.MbTrackRadioSvr",
            method: "get_radio_track",
            params: params,
            cred: cred
        )
        guard let tracks = data["tracks"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music recommendations")
        }
        return tracks.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
    }

    private func newSongList() async throws -> [ProviderSong] {
        let data = try await client.operation(
            module: "newsong.NewSongServer",
            method: "get_new_song_info",
            param: ["type": 5]
        )
        guard let list = data["songlist"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music new songs")
        }
        return list.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
    }

    private func radios() async throws -> [ProviderPlaylist] {
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "pf.radiosvr",
            method: "GetRadiolist",
            params: ["uin": cred.id],
            cred: cred
        )
        let groups = data["radio_list"] as? [[String: Any]] ?? []
        var seen = Set<Int>()
        var out: [ProviderPlaylist] = []
        for g in groups {
            for row in (g["list"] as? [[String: Any]] ?? []) {
                let id = QQMusicHelpers.int(row["id"])
                let name = QQMusicHelpers.str(row["title"])
                guard id > 0, !name.isEmpty, seen.insert(id).inserted else { continue }
                var pl = ProviderPlaylist(
                    id: id, name: name,
                    coverURL: QQMusicHelpers.normalizedImageURL(row["pic_url"]),
                    trackCount: 0, source: .qq
                )
                pl.qq = QQPlaylistReference(directoryID: nil, isRadio: true)
                out.append(pl)
            }
        }
        return out
    }

    private func radioSongs(id: Int) async throws -> [ProviderSong] {
        if id == 99 { return try await guessYouLikeSongs() }
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "pf.radiosvr",
            method: "GetRadiosonglist",
            params: ["id": id, "firstplay": 0, "num": 9],
            cred: cred
        )
        guard let list = data["track_list"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music radio songs")
        }
        return list.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
    }

    func dailySongs() async throws -> [Track] {
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "music.srfDissInfo.aiDissInfo",
            method: "uniform_get_Dissinfo",
            params: ["dirid": 202, "optype": 3, "tag": 1, "userinfo": 0, "pic_dpi": 300],
            cred: cred
        )
        guard let list = data["songlist"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music daily songs")
        }
        let songs = list.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
        return try PlatformCatalogStore.shared.tracks(songs)
    }

    func recommendedSongs() async throws -> [Track] {
        let songs = hasSession ? try await guessYouLikeSongs() : await recommendSongsGuest(limit: 30)
        return try PlatformCatalogStore.shared.tracks(songs)
    }

    func personalFM() async throws -> [Track] {
        let page = (1...100).contains(fmPage) ? fmPage : 1
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "music.recommend.TrackRelationServer",
            method: "GetRadarSong",
            params: ["Page": page, "ReqType": 0, "FavSongs": [] as [Any], "EntranceSongs": [] as [Any]],
            cred: cred
        )
        let rows = (data["VecSongs"] as? [[String: Any]] ?? []).compactMap { $0["Track"] as? [String: Any] }
        let hasMore = (data["HasMore"] as? Bool) == true
        fmPage = (hasMore && page < 100) ? (page + 1) : 1
        let songs = rows.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }
        return try PlatformCatalogStore.shared.tracks(songs)
    }

    func similarSongs(id: Int, limit: Int) async throws -> [Track] {
        let song = try PlatformCatalogStore.shared.song(id)
        guard song.id > 0 else {
            throw QQMusicRPCError.notFound("QQ 音乐歌曲缺少数字 songId")
        }
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "music.recommend.TrackRelationServer",
            method: "GetSimilarSongs",
            params: ["songid": song.id],
            cred: cred
        )
        let groups = data["vecSongNew"] as? [[String: Any]] ?? []
        var rows: [[String: Any]] = []
        for g in groups {
            for s in (g["songs"] as? [[String: Any]] ?? []) {
                if let track = s["track"] as? [String: Any] { rows.append(track) }
            }
        }
        let songs = Array(rows.compactMap { QQMusicHelpers.mapSong(QQMusicHelpers.unwrapSong($0)) }.prefix(limit))
        return try PlatformCatalogStore.shared.tracks(songs)
    }

    func similarArtists(id: Int) async throws -> [ArtistSummary] {
        let artist = try PlatformCatalogStore.shared.catalogArtist(id, on: .qq)
        let mid = try await resolvedSingerMID(mid: artist.id, name: artist.name)
        let data = try await client.operation(
            module: "music.SimilarSingerSvr",
            method: "GetSimilarSingerList",
            param: ["singerMid": mid, "number": 10]
        )
        let list = data["singerlist"] as? [[String: Any]] ?? []
        let mapped: [ProviderArtist] = list.compactMap { r in
            let smid = QQMusicHelpers.str(r["singerMid"])
            let name = QQMusicHelpers.str(r["singerName"])
            guard !smid.isEmpty, !name.isEmpty else { return nil }
            let cover = QQMusicHelpers.normalizedImageURL(r["singerPic"]) ?? QQMusicHelpers.singerPhotoURL(mid: smid)
            return ProviderArtist(id: smid, name: name, coverURL: cover, source: .qq)
        }
        return try PlatformCatalogStore.shared.registerProviderArtists(mapped, provider: .qq)
    }

    func newAlbums(limit: Int, offset: Int) async throws -> [AlbumSummary] {
        let data = try await client.operation(
            module: "newalbum.NewAlbumServer",
            method: "get_new_album_info",
            param: ["area": 1, "sin": 0, "start": offset, "num": min(60, limit)]
        )
        let list = data["albums"] as? [[String: Any]] ?? []
        let mapped: [ProviderAlbum] = list.compactMap { row in
            let mid = QQMusicHelpers.str(row["mid"])
            let name = QQMusicHelpers.str(row["name"])
            guard !mid.isEmpty, !name.isEmpty else { return nil }
            let singers = (row["singers"] as? [[String: Any]] ?? [])
                .map { QQMusicHelpers.str($0["name"]) }.filter { !$0.isEmpty }.joined(separator: " / ")
            let trackCount = QQMusicHelpers.optionalInt((row["ex"] as? [String: Any])?["track_nums"])
            return ProviderAlbum(
                id: mid, name: name, artistName: singers,
                coverURL: QQMusicHelpers.photoURL(mid: mid),
                source: .qq, trackCount: trackCount
            )
        }
        return try PlatformCatalogStore.shared.registerProviderAlbums(mapped, provider: .qq)
    }

    func topArtists(limit: Int) async throws -> [ArtistSummary] {
        let data = try await client.operation(
            module: "music.musichallSinger.SingerList",
            method: "GetSingerListIndex",
            param: ["area": -100, "sex": -100, "genre": -100, "index": -100, "sin": 0, "cur_page": 1]
        )
        let list = data["singerlist"] as? [[String: Any]] ?? []
        let mapped: [ProviderArtist] = Array(list.compactMap { row in
            let mid = QQMusicHelpers.str(row["singer_mid"])
            let name = QQMusicHelpers.str(row["singer_name"])
            guard !mid.isEmpty, !name.isEmpty else { return nil }
            let cover = QQMusicHelpers.normalizedImageURL(row["singer_pic"]) ?? QQMusicHelpers.singerPhotoURL(mid: mid)
            return ProviderArtist(id: mid, name: name, coverURL: cover, source: .qq)
        }.prefix(limit))
        return try PlatformCatalogStore.shared.registerProviderArtists(mapped, provider: .qq)
    }

    // MARK: - PlatformHomeFeed

    private func fetchRecommendedPlaylistsOptional(limit: Int) async -> [ProviderPlaylist]? {
        try? await recommendedPlaylists(limit: limit)
    }

    private func fetchTrendingSongsOptional() async -> [ProviderSong]? {
        if hasSession {
            return try? await guessYouLikeSongs()
        }
        return await recommendSongsGuest(limit: 30)
    }

    private func fetchRadiosOptional() async -> [ProviderPlaylist]? {
        guard hasSession else { return [] }
        return try? await radios()
    }

    private func fetchNewSongsOptional() async -> [ProviderSong]? {
        try? await newSongList()
    }

    func homeFeed() async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        async let playlistsTask = fetchRecommendedPlaylistsOptional(limit: 30)
        async let songsTask = fetchTrendingSongsOptional()
        async let radiosTask = fetchRadiosOptional()
        async let newSongsTask = fetchNewSongsOptional()

        let (playlists, songs, radioList, fresh) = await (playlistsTask, songsTask, radiosTask, newSongsTask)
        if playlists == nil && songs == nil {
            throw ProviderRequestError.network
        }

        let store = PlatformCatalogStore.shared
        var result: [HomeDiscoverySlot: HomeDiscoveryContent] = [:]
        if let playlists, !playlists.isEmpty {
            result[.playlists] = .playlists(try playlists.map { try store.playlist($0) })
        }
        if let songs, !songs.isEmpty {
            result[.trending] = .songs(try store.tracks(songs))
        }
        if let radioList, !radioList.isEmpty {
            result[.radios] = .playlists(try radioList.map { try store.playlist($0) })
        }
        if let fresh, !fresh.isEmpty {
            result[.newSongs] = .songs(try store.tracks(fresh))
        }
        return result
    }

    // MARK: - PlatformExplore & PlatformCategoryPlaylists

    var exploreShelves: [ExploreShelf] { cachedExploreShelves }

    func refreshExploreShelves() async -> Bool? {
        guard let data = try? await client.operation(
            module: "music.web_category_svr",
            method: "get_hot_category",
            param: ["qq": ""]
        ) else { return nil }
        let groups = data["category"] as? [[String: Any]] ?? []
        var seen = Set<Int>()
        var shelves: [ExploreShelf] = [.recommended]
        var names: [String: Int] = [:]
        for g in groups {
            for item in (g["items"] as? [[String: Any]] ?? []) {
                let id = QQMusicHelpers.int(item["item_id"])
                let name = QQMusicHelpers.str(item["item_name"])
                guard id > 0, !name.isEmpty, seen.insert(id).inserted else { continue }
                shelves.append(ExploreShelf(title: name, feed: .category(id), tier: .styles))
                names[name] = id
            }
        }
        let changed = shelves.map(\.feed) != cachedExploreShelves.map(\.feed)
        cachedExploreShelves = shelves
        categoryIDByName = names
        return changed
    }

    private func categoryPlaylistsByID(_ categoryID: Int, offset: Int) async throws -> (playlists: [PlaylistSummary], hasMore: Bool, total: Int) {
        let size = 25
        let page = max(offset, 0) / size
        let data = try await client.operation(
            module: "music.playlist.PlayListCategory",
            method: "get_category_content",
            param: ["caller": "0", "category_id": categoryID, "page": page, "size": size, "use_page": 1]
        )
        guard QQMusicHelpers.int(data["retcode"]) == 0,
              let content = data["content"] as? [String: Any],
              let rows = content["v_item"] as? [[String: Any]] else {
            throw QQMusicRPCError.invalidResponse("QQ Music category playlists")
        }
        let store = PlatformCatalogStore.shared
        let items = try rows.compactMap { QQMusicHelpers.mapFeedPlaylist($0)?.playlist }
            .map { try store.playlist($0) }
        let total = QQMusicHelpers.int(content["total_cnt"])
        return (items, (page + 1) * size < total, total)
    }

    func explorePage(_ feed: ExploreFeed, cursor: ExploreCursor) async throws -> ExplorePage {
        guard let rawCategory = feed.category, let categoryID = Int(rawCategory) else {
            return try await recommendedExplorePage()
        }
        let result = try await categoryPlaylistsByID(categoryID, offset: cursor.offset)
        let nextCursor = result.hasMore ? ExploreCursor(offset: cursor.offset + 25) : nil
        return ExplorePage(playlists: result.playlists, next: nextCursor)
    }

    func categoryPlaylists(category: String, order: String, limit: Int, offset: Int) async throws -> CategoryPlaylistsPage {
        if ["全部", "推荐歌单"].contains(category) {
            let items = offset == 0 ? try await PlatformCatalogStore.shared.recommendedPlaylists(limit: limit) : []
            return CategoryPlaylistsPage(playlists: items, total: items.count, more: false)
        }
        if categoryIDByName.isEmpty { _ = await refreshExploreShelves() }
        guard let categoryID = Int(category) ?? categoryIDByName[category] else {
            throw MusicProviderError.unsupported
        }
        let result = try await categoryPlaylistsByID(categoryID, offset: offset)
        return CategoryPlaylistsPage(playlists: result.playlists, total: result.total, more: result.hasMore)
    }
}

// MARK: - Cloud Drive & Listening Ranking

extension QQMusicPlatform: PlatformCloudDrive, PlatformRankingPeriods {
    func cloudSongs() async throws -> CloudPage {
        let cred = try client.requireCollectionCredential()
        let store = PlatformCatalogStore.shared
        enum Entry {
            case matched(ProviderSong)
            case unmatched(CloudSongItem)
        }
        var entries: [Entry] = []
        var matchedSongs: [ProviderSong] = []
        var seen = Set<String>()

        for page in 1...10 {
            let data = try await client.collectionOperation(
                module: "music.WeiyunMusic.WeiyunMusicRead",
                method: "GetMatchAudio",
                params: ["uin": cred.id, "file_id": "", "page_no": page, "page_size": 2000],
                cred: cred
            )
            let rows = data["info_list"] as? [[String: Any]] ?? []
            let prev = entries.count
            for (index, row) in rows.enumerated() {
                let rawFileID = QQMusicHelpers.str(row["file_id"])
                let fileID = rawFileID.isEmpty ? "\(page):\(index)" : rawFileID
                guard seen.insert(fileID).inserted else { continue }
                var name = QQMusicHelpers.str(row["filename"])
                if !name.isEmpty,
                   let decoded = Data(base64Encoded: name).flatMap({ String(data: $0, encoding: .utf8) }),
                   !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                    name = decoded
                }
                let song = (row["song_info"] as? [String: Any]).flatMap { QQMusicHelpers.mapSong($0) }
                let playable = QQMusicHelpers.int(row["matched"]) != 2 && !(song?.qq?.mid ?? "").isEmpty
                if playable, let song {
                    matchedSongs.append(song)
                    entries.append(.matched(song))
                } else {
                    let unmatchedID = PlatformCatalogStore.identifier(provider: .qq, kind: "cloud", value: fileID)
                    let displayName = name.isEmpty ? (song?.name ?? "") : name
                    entries.append(.unmatched(CloudSongItem(songId: unmatchedID, songName: displayName, fileSize: 0)))
                }
            }
            if QQMusicHelpers.int(data["has_more"]) != 1 || entries.count == prev { break }
        }
        let tracks = try store.tracks(matchedSongs)
        var trackIndex = 0
        var items: [CloudSongItem] = []
        items.reserveCapacity(entries.count)
        for entry in entries {
            switch entry {
            case .matched:
                items.append(CloudSongItem(track: tracks[trackIndex], fileSize: 0))
                trackIndex += 1
            case .unmatched(let item):
                items.append(item)
            }
        }
        return CloudPage(data: items, hasMore: false, size: nil, maxSize: nil)
    }

    var rankingPeriods: [(title: String, value: Int)] {
        [("日", 1), ("周", 2), ("月", 3), ("年", 4)]
    }

    func playRanking(week: Bool) async throws -> [PlayRecordItem] {
        try await listeningRank(period: week ? 2 : 4)
    }

    func listeningRank(period: Int) async throws -> [PlayRecordItem] {
        let cred = try client.requireCollectionCredential()
        let data = try await client.collectionOperation(
            module: "music.individuation.ListenReportSvr",
            method: "GetRank",
            params: ["type": period, "uin": "", "version": "v2", "token": ""],
            cred: cred
        )
        let rows = data["rank"] as? [[String: Any]] ?? []
        var pairs: [(song: ProviderSong, count: Int)] = []
        for row in rows {
            guard let trackDict = row["track"] as? [String: Any],
                  let song = QQMusicHelpers.mapSong(trackDict),
                  let count = QQMusicHelpers.optionalInt(row["listenCnt"]), count >= 0 else { continue }
            pairs.append((song, count))
        }
        let tracks = try PlatformCatalogStore.shared.tracks(pairs.map(\.song))
        return zip(tracks, pairs).map { PlayRecordItem(song: $0.0, playCount: $0.1.count) }
    }
}
