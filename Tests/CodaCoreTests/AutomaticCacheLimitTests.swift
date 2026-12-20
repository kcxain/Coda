import Testing
@testable import CodaCore

@Suite("Automatic song cache limit")
struct AutomaticCacheLimitTests {
    @Test func takesTwoPercentOfRecoverableSpaceWithinLeanBounds() {
        // 50 GB * 2% = 1,000 MB (within 512...1,500 MB)
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 50_000_000_000, cacheBytes: 0) == 1_000)
        // 10 GB * 2% = 200 MB -> clamped to minimumMB (512 MB)
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 10_000_000_000, cacheBytes: 0) == 512)
        // 900 GB * 2% = 18,000 MB -> clamped to maximumMB (1,500 MB)
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 900_000_000_000, cacheBytes: 0) == 1_500)
        // Filling the cache does not shrink its own allowance.
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 49_000_000_000, cacheBytes: 1_000_000_000) == 1_000)
    }

    @Test func neverReachesIntoTheReservedSpace() {
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 1_300_000_000, cacheBytes: 0) == 300)
        #expect(AutomaticCacheLimit.megabytes(freeBytes: 800_000_000, cacheBytes: 0) == 0)
        #expect(AutomaticCacheLimit.megabytes(freeBytes: -1, cacheBytes: -1) == 0)
    }
}
