import Foundation
import Testing
@testable import CodaCore

@Suite("Native platforms API optimizations and correctness fixes")
struct NativePlatformsOptimizationTests {
    @Test func nativePlatformsAdoptNewProtocols() {
        #expect((BilibiliPlatform.self as Any.Type) is any PlatformPlaybackResume.Type)
        #expect((QQMusicPlatform.self as Any.Type) is any PlatformStreamInvalidation.Type)
        #expect((YouTubeMusicPlatform.self as Any.Type) is any PlatformExplore.Type)
    }

    @Test func youtubeMusicColdStartAllowsPremiumUserWhenHighQualityAACPresent() {
        let futureExpire = Int(Date().timeIntervalSince1970) + 7200
        let url = "https://rr1---sn-test.googlevideo.com/videoplayback?id=abc&itag=141&mime=audio%2Fmp4&expire=\(futureExpire)&sparams=id,itag,mime,expire&clen=4000000&dur=200.0"
        let payload: [String: Any] = [
            "playabilityStatus": ["status": "OK"],
            "videoDetails": ["videoId": "abcdefghijk", "lengthSeconds": "200"],
            "streamingData": [
                "requiresPremium": true,
                "adaptiveFormats": [[
                    "itag": 141,
                    "url": url,
                    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "audioQuality": "AUDIO_QUALITY_HIGH",
                    "bitrate": 256_000,
                    "contentLength": "4000000",
                    "approxDurationMs": "200000"
                ]]
            ]
        ]

        // Cold-start signed-in Premium user (`isPremium == false` because session.premium == nil)
        let signedInResult = YouTubeMusicCipher.extractStreams(
            from: payload,
            videoID: "abcdefghijk",
            signatureTimestamp: nil,
            isPremium: false,
            isSignedIn: true
        )
        #expect(signedInResult.hasHighQualityAAC)
        #expect(!signedInResult.isMembershipRequired)
        #expect(signedInResult.playable.count == 1)
        #expect(signedInResult.playable.first?.quality == .exhigh)

        // Signed-out guest still gets rejected when `requiresPremium == true`
        let guestResult = YouTubeMusicCipher.extractStreams(
            from: payload,
            videoID: "abcdefghijk",
            signatureTimestamp: nil,
            isPremium: false,
            isSignedIn: false
        )
        #expect(!guestResult.hasHighQualityAAC)
        #expect(guestResult.isMembershipRequired)
        #expect(guestResult.playable.isEmpty)
    }

    @Test func bilibiliFallbackCandidatesNeverExceedRequestedQuality() {
        let standard = BilibiliAudioStream(
            id: 30216, codec: .aac, urls: ["https://upos-sz.bilivideo.com/a.m4s"],
            bitrate: 64_000, quality: .standard, actual: .standard, durationMS: 180_000
        )
        let higher = BilibiliAudioStream(
            id: 30232, codec: .aac, urls: ["https://upos-sz.bilivideo.com/b.m4s"],
            bitrate: 132_000, quality: .higher, actual: .higher, durationMS: 180_000
        )
        let exhigh = BilibiliAudioStream(
            id: 30280, codec: .aac, urls: ["https://upos-sz.bilivideo.com/c.m4s"],
            bitrate: 192_000, quality: .exhigh, actual: .exhigh, durationMS: 180_000
        )
        let hires = BilibiliAudioStream(
            id: 30251, codec: .flac, urls: ["https://upos-sz.bilivideo.com/d.m4s"],
            bitrate: 1_200_000, quality: .hires, actual: .hires, durationMS: 180_000
        )
        let dolby = BilibiliAudioStream(
            id: 30250, codec: .dolby, urls: ["https://upos-sz.bilivideo.com/e.m4s"],
            bitrate: 384_000, quality: .sky, actual: .sky, durationMS: 180_000
        )
        let all = [standard, higher, exhigh, hires, dolby]

        let higherFallbacks = BilibiliClient.fallbackCandidates(primary: higher, allStreams: all)
        #expect(higherFallbacks.map(\.id) == [30232, 30216])

        let standardFallbacks = BilibiliClient.fallbackCandidates(primary: standard, allStreams: all)
        #expect(standardFallbacks.map(\.id) == [30216])

        let hiresFallbacks = BilibiliClient.fallbackCandidates(primary: hires, allStreams: all)
        #expect(hiresFallbacks.map(\.id) == [30251, 30280, 30232, 30216])
    }

    @Test func sessionStoresSynchronizeGenerationAndFingerprint() {
        let biliStore = BilibiliSessionStore()
        #expect(!biliStore.hasCredentials)
        #expect(biliStore.snapshot().generation == 0)

        biliStore.update(credentials: ["SESSDATA": "abc", "bili_jct": String(repeating: "a", count: 32)], fingerprint: "fp1")
        #expect(biliStore.hasCredentials)
        #expect(biliStore.fingerprint == "fp1")
        #expect(biliStore.snapshot().generation == 1)

        // Renewed credentials bump generation and update fingerprint atomically.
        biliStore.update(credentials: ["SESSDATA": "xyz", "bili_jct": String(repeating: "b", count: 32)], fingerprint: "fp2")
        #expect(biliStore.fingerprint == "fp2")
        #expect(biliStore.snapshot().generation == 2)

        let ytStore = YouTubeMusicSessionStore()
        #expect(ytStore.snapshot().generation == 0)
        let parsed = YouTubeMusicSession.parse(credentials: ["SAPISID": "secret1", "SID": "sid1", "userid": "UC1234567890123456789012"])
        #expect(parsed != nil)
        ytStore.replace(parsed)
        #expect(ytStore.snapshot().generation == 1)
        ytStore.updatePremium(true)
        ytStore.updateVisitor("CgVisitor")
        // Metadata updates keep generation intact so response caches stay warm.
        #expect(ytStore.snapshot().generation == 1)
        #expect(ytStore.session?.premium == true)
        #expect(ytStore.session?.visitor == "CgVisitor")
    }

    @Test func bilibiliTrackStripsUnusedPluginDataAndExtractsKnownCreditKey() throws {
        let row: JSONValue = .object([
            "bvid": .string("BV1xx411c7mD"),
            "cid": .number(123456),
            "aid": .number(789012),
            "title": .string("周杰伦《晴天》官方MV"),
            "videos": .number(1),
            "duration": .number(269),
            "author": .string("音乐搬运"),
            "mid": .number(42),
            "desc": .string("完整版")
        ])
        let song = try #require(BilibiliModels.track(row: row))
        let data = try #require(song.reference.pluginData)
        #expect(data[PluginData.handleKey]?.string == "BV1xx411c7mD:123456")
        #expect(data["bvid"]?.string == "BV1xx411c7mD")
        #expect(data["cid"]?.string == "123456")
        #expect(data["aid"]?.string == "789012")
        #expect(data["videoTitle"] == nil)
        #expect(data["uploader"] == nil)
        #expect(data["versions"] == nil)
        #expect(data["multi"] == nil)
        #expect(data["part"] == nil)

        let creditKey = BilibiliModels.knownCreditKey(row: row)
        #expect(creditKey == "晴天\t周杰伦")

        let playlist = BilibiliModels.playlist(handle: "fav:1", title: "测试收藏", description: "很长的简介")
        #expect(playlist.reference.pluginData?["_description"] == nil)
    }

    @Test func unifiedFlacTierParserHandlesStreaminfoAndLeadingMetadataBlocks() {
        func makeStreamInfo(sampleRate: Int, bitDepth: Int, channels: Int = 2) -> Data {
            var block = Data(count: 34)
            let bps = bitDepth - 1
            let ch = channels - 1
            block[10] = UInt8((sampleRate >> 12) & 0xFF)
            block[11] = UInt8((sampleRate >> 4) & 0xFF)
            block[12] = UInt8(((sampleRate & 0x0F) << 4) | ((ch & 0x07) << 1) | ((bps >> 4) & 0x01))
            block[13] = UInt8((bps & 0x0F) << 4)
            return block
        }

        // Standard 44.1kHz / 16-bit FLAC
        var cdFlac = Data("fLaC".utf8)
        cdFlac.append(contentsOf: [0x80, 0x00, 0x00, 34])
        cdFlac.append(makeStreamInfo(sampleRate: 44_100, bitDepth: 16))
        #expect(AudioQualityCheck.flacTier(header: cdFlac) == .lossless)
        #expect(QQMusicHelpers.parseFlacTier(cdFlac) == .lossless)

        // Hi-Res 96kHz / 24-bit preceded by a 4-byte PADDING block (type 1)
        var paddedHiRes = Data("fLaC".utf8)
        paddedHiRes.append(contentsOf: [0x01, 0x00, 0x00, 4, 0, 0, 0, 0])
        paddedHiRes.append(contentsOf: [0x80, 0x00, 0x00, 34])
        paddedHiRes.append(makeStreamInfo(sampleRate: 96_000, bitDepth: 24))
        #expect(AudioQualityCheck.flacTier(header: paddedHiRes) == .hires)
        #expect(QQMusicHelpers.parseFlacTier(paddedHiRes) == .hires)
    }

    @Test func catalogTrimCapsEphemeralSongsWhileKeepingPinnedAndRecent() {
        var catalog = PlatformCatalogStore.Catalog()
        var touchOrder: [Int: UInt64] = [:]
        for i in 1...10 {
            let id = -i
            catalog.songs[id] = ProviderSong(
                id: i, name: "Song \(i)", artists: "Artist", album: "Album",
                coverURL: nil, duration: 180, source: .qq, qqMid: "mid\(i)"
            )
            touchOrder[id] = UInt64(i)
        }
        PlatformCatalogStore.trim(
            &catalog,
            pinnedSongIDs: [-1, -2],
            touchOrder: touchOrder,
            maxEphemeralSongs: 5
        )
        // Pinned songs (-1, -2) + 5 newest unpinned (-6...-10) survive; oldest unpinned (-3, -4, -5) evicted.
        #expect(catalog.songs[-1] != nil)
        #expect(catalog.songs[-2] != nil)
        #expect(catalog.songs[-3] == nil)
        #expect(catalog.songs[-4] == nil)
        #expect(catalog.songs[-5] == nil)
        for i in 6...10 {
            #expect(catalog.songs[-i] != nil)
        }
        #expect(catalog.songs.count == 7)
    }

    @Test func amllLookupIndexesIDsAndTitleTokensInConstantTime() throws {
        let jsonl = """
        {"metadata":[["musicName",["晴天"]],["artists",["周杰伦"]],["ncmMusicId",["186016"]],["qqMusicId",["0039MnYb0qxYhV"]]],"rawLyricFile":"1.ttml"}
        {"metadata":[["musicName",["Idol (アイドル)"]],["artists",["YOASOBI"]],["ncmMusicId",["2048982668"]]],"rawLyricFile":"2.ttml"}
        {"metadata":[["musicName",["夜曲"]],["artists",["周杰伦"]],["qqMusicId",["001abc"]]],"rawLyricFile":"3.ttml"}
        """
        let entries = AMLLLyricsIndexEntry.parse(jsonl: jsonl)
        let lookup = AMLLLyricsLookup(entries: entries)

        #expect(lookup.entry(ncmID: "186016", qqMid: nil)?.rawLyricFile == "1.ttml")
        #expect(lookup.entry(ncmID: nil, qqMid: "001abc")?.rawLyricFile == "3.ttml")
        #expect(lookup.entry(ncmID: "999999", qqMid: "0039MnYb0qxYhV")?.rawLyricFile == "1.ttml")

        let track = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":7,"name":"アイドル","ar":[{"id":2,"name":"YOASOBI"}],"al":{"id":3,"name":"Idol"},"dt":210000}"#.utf8
        ))
        let candidates = lookup.titleCandidates(for: track)
        #expect(candidates.map(\.rawLyricFile) == ["2.ttml"])
    }

    @Test func automaticLyricsShortCircuitsOnExactIDSyllableSyncedHit() async throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":1,"name":"晴天","ar":[{"id":2,"name":"周杰伦"}],"al":{"id":3,"name":"叶惠美"},"dt":269000}"#.utf8
        ))
        let response = try AlternativeLyricsAPI.response(
            lrc: "[00:10.00]你好世界\n[00:12.00]再次见面",
            yrc: "[10000,2000](10000,1000,0)你好(11000,1000,0)世界\n[12000,2000](12000,1000,0)再次(13000,1000,0)见面"
        )
        let exact = LyricsCandidate(
            source: .amll, id: "1", title: "晴天", artists: ["周杰伦"],
            album: "叶惠美", duration: 269, response: response, matchedByID: true
        )

        let start = ContinuousClock.now
        let selection = try await AlternativeLyricsAPI.automatic(
            track: track,
            timeout: 5.0,
            providers: [.amll, .lrclib]
        ) { source in
            if source == .amll { return [exact] }
            try await Task.sleep(for: .seconds(5))
            return []
        }
        let elapsed = start.duration(to: .now)
        #expect(selection.source == .amll)
        #expect(elapsed < .seconds(2))
    }

    @Test func sharedPercentEncodeAndDirectModelInitializers() {
        #expect(NativePlatformHTTP.percentEncode("a b+c/d~e-f_g.h") == "a%20b%2Bc%2Fd~e-f_g.h")
        #expect(QQMusicHelpers.percentEncode("a b+c/d~e-f_g.h") == "a%20b%2Bc%2Fd~e-f_g.h")

        let urlData = SongURLData(id: -1, url: "https://example.com/a.flac", br: 999_000, size: 1234, type: "flac", level: "lossless", time: 180_000, code: 200)
        #expect(urlData.reportedLevel == "lossless")
        #expect(urlData.resolvedAudioQuality == .lossless)

        let profile = UserProfile(userId: -10, nickname: "Tester", avatarUrl: "https://example.com/a.png", vipType: 1)
        #expect(profile.userId == -10 && profile.nickname == "Tester" && profile.vipType == 1)

        let album = AlbumDetail(id: -20, name: "Album", picUrl: "https://example.com/al.jpg", size: 10)
        #expect(album.id == -20 && album.size == 10)

        let cloud = CloudSongItem(songId: -30, songName: "Unmatched.mp3", fileSize: 0)
        #expect(cloud.id == -30 && cloud.songName == "Unmatched.mp3" && cloud.simpleSong == nil)

        let comment = SongComment(commentId: 1, user: .init(userId: 2, nickname: "User", avatarUrl: nil), content: "Nice", time: 1000, likedCount: 5, liked: true)
        let page = SongCommentsPage(comments: [comment], hotComments: [], total: 1, more: false, hasMore: false)
        #expect(page.items(for: .latest) == [comment])
        #expect(page.items(for: .hot).isEmpty)
    }
}
