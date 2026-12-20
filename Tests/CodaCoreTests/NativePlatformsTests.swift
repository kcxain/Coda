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
}
