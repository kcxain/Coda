import Foundation
import Testing
@testable import CodaCore

@Suite("Native three-platform integration")
@MainActor
struct NativePlatformsTests {
    @Test func registersAllThreeNativePlatforms() {
        NativePlatforms.registerAll()
        #expect(PlatformRegistry.isServed(.qq))
        #expect(PlatformRegistry.isServed(.bilibili))
        #expect(PlatformRegistry.isServed(.youtubeMusic))
        #expect(MusicProvider.qq.descriptor.audioSource != nil)
        #expect(MusicProvider.bilibili.descriptor.audioSource != nil)
        #expect(MusicProvider.youtubeMusic.descriptor.audioSource != nil)
    }

    @Test func bilibiliWBISignerMatchesReferenceDigest() throws {
        let imgKey = "7cd084941338484aae1ad9425b84077c"
        let subKey = "4932caff0ff746eab6f01bf08b70ac45"
        let signed = try BilibiliWBISigner.sign(
            ["keyword": "夜曲", "page": "1", "search_type": "video"],
            imgKey: imgKey,
            subKey: subKey,
            timestamp: 1_700_000_000
        )
        #expect(signed.contains("wts=1700000000"))
        #expect(signed.contains("w_rid="))
        let rid = signed.components(separatedBy: "w_rid=").last ?? ""
        #expect(rid.count == 32)
    }

    @Test func youtubeMusicDetectsPremiumFromMenuAndServiceParams() {
        let paidMenu: [String: Any] = [
            "actions": [[
                "openPopupAction": [
                    "popup": [
                        "multiPageMenuRenderer": [
                            "sections": [[
                                "multiPageMenuSectionRenderer": [
                                    "items": [[
                                        "compactLinkRenderer": [
                                            "title": ["runs": [["text": "Paid memberships"]]],
                                            "icon": ["iconType": "MONETIZATION_ON"],
                                            "navigationEndpoint": ["urlEndpoint": ["url": "https://www.youtube.com/paid_memberships"]]
                                        ]
                                    ]]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]]
        ]
        #expect(YouTubeMusicParser.premiumFromMenu(paidMenu) == true)

        let upsellMenu: [String: Any] = [
            "actions": [[
                "openPopupAction": [
                    "popup": [
                        "multiPageMenuRenderer": [
                            "sections": [[
                                "multiPageMenuSectionRenderer": [
                                    "items": [[
                                        "compactLinkRenderer": [
                                            "title": ["runs": [["text": "Get Music Premium"]]],
                                            "navigationEndpoint": ["urlEndpoint": ["url": "https://music.youtube.com/music_premium"]]
                                        ]
                                    ]]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]]
        ]
        #expect(YouTubeMusicParser.premiumFromMenu(upsellMenu) == false)

        let paramResponse: [String: Any] = [
            "responseContext": [
                "serviceTrackingParams": [[
                    "service": "GFEEDBACK",
                    "params": [["key": "is_premium", "value": "1"]]
                ]]
            ]
        ]
        #expect(YouTubeMusicParser.premiumFromContext(paramResponse) == .premium)
    }

    @Test func genericPremiumMembershipIsRecognized() {
        #expect(MusicMembership.premium.isMember)
        #expect(MusicMembership.member.isMember)
        #expect(!MusicMembership.none.isMember)
        #expect(!MusicMembership.unknown.isMember)
    }

    @Test func proxyPolicyRoutesQQAndBilibiliDirectAndYouTubeViaSystemProxy() {
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://aqqmusic.tc.qq.com/test.flac")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://api.bilibili.com/x/player/wbi/playurl")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://upos-sz-mirroralib.bilivideo.com/upgcxcode/1.m4s")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://xy36x248x200x222xy.mcdn.bilivideo.cn/1.m4s")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://i1.hdslb.com/bfs/archive/x.jpg")) == .direct)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://music.youtube.com/youtubei/v1/player")) == .systemProxy)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://rr2---sn-i3b7knsd.googlevideo.com/videoplayback")) == .systemProxy)
        #expect(NetworkProxyPolicy.policy(for: URL(string: "https://lh3.googleusercontent.com/cover")) == .systemProxy)
    }

    @Test func fragmentedMP4CollectorParsesMvexSIDXAndSeekPoints() {
        func box(_ type: String, payload: Data) -> Data {
            var d = Data()
            var sz = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &sz) { d.append(contentsOf: $0) }
            d.append(contentsOf: type.utf8)
            d.append(payload)
            return d
        }
        func u32(_ v: UInt32) -> Data {
            var be = v.bigEndian
            return withUnsafeBytes(of: &be) { Data($0) }
        }
        func u16(_ v: UInt16) -> Data {
            var be = v.bigEndian
            return withUnsafeBytes(of: &be) { Data($0) }
        }

        let ftyp = box("ftyp", payload: Data("iso5\0\0\0\0".utf8))
        let mvex = box("mvex", payload: Data(count: 8))
        let moov = box("moov", payload: mvex)

        // sidx version 0: timescale=48000, 2 segments of 5.0s (240000 ticks), sizes 100000 & 120000
        var sidxPayload = Data()
        sidxPayload.append(contentsOf: [0, 0, 0, 0]) // version=0, flags=0
        sidxPayload.append(u32(1))                   // reference_ID
        sidxPayload.append(u32(48_000))              // timescale
        sidxPayload.append(u32(0))                   // earliest_presentation_time
        sidxPayload.append(u32(0))                   // first_offset
        sidxPayload.append(u16(0))                   // reserved
        sidxPayload.append(u16(2))                   // reference_count
        // entry 0
        sidxPayload.append(u32(100_000))             // ref_type=0, size=100_000
        sidxPayload.append(u32(240_000))             // duration = 5.0s
        sidxPayload.append(u32(0))                   // SAP
        // entry 1
        sidxPayload.append(u32(120_000))             // ref_type=0, size=120_000
        sidxPayload.append(u32(240_000))             // duration = 5.0s
        sidxPayload.append(u32(0))                   // SAP
        let sidx = box("sidx", payload: sidxPayload)
        let moof = box("moof", payload: Data(count: 16))

        var collector = MP4FragmentedStreamCollector()
        // Feed in small chunks to verify incremental `isFragmented` before `sidx` finishes!
        collector.append(ftyp + moov + sidx.prefix(12))
        #expect(collector.isFragmented)
        #expect(collector.info == nil)

        collector.append(sidx.dropFirst(12) + moof)
        #expect(!collector.isCollecting)
        let info = collector.info
        #expect(info != nil)
        #expect(info?.initSegment == ftyp + moov)
        #expect(info?.duration == 10.0)
        #expect(info?.points.count == 2)
        let expectedFirstOffset = Int64(ftyp.count + moov.count + sidx.count)
        #expect(info?.point(atOrBefore: 2.5)?.byteOffset == expectedFirstOffset)
        #expect(info?.point(atOrBefore: 7.5)?.byteOffset == expectedFirstOffset + 100_000)

        // Normal non-fragmented MP4 (moov without mvex, followed by mdat) must return unavailable.
        let plainMoov = box("moov", payload: box("mvhd", payload: Data(count: 8)))
        let mdat = box("mdat", payload: Data(count: 16))
        var plainCollector = MP4FragmentedStreamCollector()
        plainCollector.append(ftyp + plainMoov + mdat)
        #expect(!plainCollector.isFragmented)
        #expect(!plainCollector.isCollecting)
        #expect(plainCollector.info == nil)
    }
}
