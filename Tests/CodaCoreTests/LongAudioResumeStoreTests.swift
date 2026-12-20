import Foundation
import Testing
import zlib
@testable import CodaCore

@MainActor
@Suite("Long-audio resume store")
struct LongAudioResumeStoreTests {
    private func makeTrack(id: Int, name: String = "Concert", durationSeconds: TimeInterval) throws -> Track {
        let json: [String: Any] = [
            "id": id,
            "name": name,
            "dt": Int(durationSeconds * 1000),
            "ar": [["id": 1, "name": "Artist"]],
            "al": ["id": 1, "name": "Live Album"],
        ]
        return try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func enforcesMinimumDurationThreshold() throws {
        let store = LongAudioResumeStore(fileURL: nil)
        let shortTrack = try makeTrack(id: 1, durationSeconds: 599)
        let longTrack = try makeTrack(id: 2, durationSeconds: 600)

        store.record(track: shortTrack, position: 120)
        #expect(store.position(for: shortTrack) == nil)
        #expect(store.count == 0)

        store.record(track: longTrack, position: 120)
        #expect(store.position(for: longTrack) == 120)
        #expect(store.count == 1)
    }

    @Test func enforcesHeadAndTailMarginsAndClearsOnFinish() throws {
        let store = LongAudioResumeStore(fileURL: nil)
        let track = try makeTrack(id: 10, durationSeconds: 1_200)

        // Too close to start (< 10s): not saved.
        store.record(track: track, position: 9.9)
        #expect(store.position(for: track) == nil)

        // Valid middle position: saved.
        store.record(track: track, position: 10)
        #expect(store.position(for: track) == 10)

        store.record(track: track, position: 1_185)
        #expect(store.position(for: track) == 1_185)

        // Within last 15s of track: clears existing resume point.
        store.record(track: track, position: 1_185.1)
        #expect(store.position(for: track) == nil)

        // Saving again then seeking back near 0s clears existing resume point.
        store.record(track: track, position: 420)
        #expect(store.position(for: track) == 420)
        store.record(track: track, position: 3)
        #expect(store.position(for: track) == nil)

        // Explicit clear on track finish.
        store.record(track: track, position: 600)
        store.clear(track: track)
        #expect(store.position(for: track) == nil)
    }

    @Test func evictsLeastRecentlyUpdatedBeyondMaximumEntries() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let store = LongAudioResumeStore(fileURL: nil, now: { clock })

        for id in 1...105 {
            clock.addTimeInterval(1)
            let track = try makeTrack(id: id, name: "Show \(id)", durationSeconds: 1_800)
            store.record(track: track, position: 300)
        }

        #expect(store.count == LongAudioResumeStore.maximumEntries)
        for evictedID in 1...5 {
            let track = try makeTrack(id: evictedID, name: "Show \(evictedID)", durationSeconds: 1_800)
            #expect(store.position(for: track) == nil)
        }
        for retainedID in 6...105 {
            let track = try makeTrack(id: retainedID, name: "Show \(retainedID)", durationSeconds: 1_800)
            #expect(store.position(for: track) == 300)
        }
    }

    @Test func persistsAndReloadsFromDiskAndSupportsFallbackIdentity() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("long-audio-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("resume.json")

        let original = try makeTrack(id: 500, name: "Live Set", durationSeconds: 3_600)
        let writer = LongAudioResumeStore(fileURL: fileURL)
        writer.record(track: original, position: 1_523)
        writer.flush()

        let reader = LongAudioResumeStore(fileURL: fileURL)
        #expect(reader.position(for: original) == 1_523)

        // Same title/artist/duration under a different catalog ID matches fallback key.
        let reindexed = try makeTrack(id: 999, name: "Live Set", durationSeconds: 3_600)
        #expect(reader.position(for: reindexed) == 1_523)
    }

    @Test func formatsTimestampsForMinutesAndHours() {
        #expect(LongAudioResumeStore.formatTimestamp(0) == "00:00")
        #expect(LongAudioResumeStore.formatTimestamp(75) == "01:15")
        #expect(LongAudioResumeStore.formatTimestamp(3_599) == "59:59")
        #expect(LongAudioResumeStore.formatTimestamp(3_661) == "1:01:01")
        #expect(LongAudioResumeStore.formatTimestamp(10_560) == "2:56:00")
    }
}

@Suite("Streaming engine hardening")
struct StreamingHardeningTests {
    @Test func backpressureSuspendsAtHighWaterAndResumesAtLowWater() {
        var gate = StreamBackpressure(highWaterBytes: 4_194_304, lowWaterBytes: 2_097_152)

        #expect(gate.enqueue(bytes: 2_000_000) == .none)
        #expect(!gate.isSuspended)

        // Crossing 4 MB triggers a single suspend.
        #expect(gate.enqueue(bytes: 2_200_000) == .suspend)
        #expect(gate.isSuspended)
        #expect(gate.bufferedBytes == 4_200_000)

        // Additional in-flight chunks do not double-suspend.
        #expect(gate.enqueue(bytes: 65_536) == .none)
        #expect(gate.isSuspended)

        // Draining above low-water (2 MB) stays suspended (hysteresis).
        #expect(gate.dequeue(bytes: 1_500_000) == .none)
        #expect(gate.isSuspended)

        // Crossing <= 2 MB triggers a single resume.
        #expect(gate.dequeue(bytes: 1_000_000) == .resume)
        #expect(!gate.isSuspended)

        // Further draining does not double-resume.
        #expect(gate.dequeue(bytes: 2_000_000) == .none)
        #expect(gate.bufferedBytes == 0)

        // Reset clears suspension and buffered byte count cleanly.
        #expect(gate.enqueue(bytes: 4_500_000) == .suspend)
        gate.reset()
        #expect(gate.bufferedBytes == 0)
        #expect(!gate.isSuspended)
        #expect(gate.enqueue(bytes: 4_194_304) == .suspend)
    }

    @Test func mp4RestructureFixesCo64ChecksBoundsAndDistinguishesNeedMoreVsOptimized() throws {
        // Regression test: previously typed as "c064" instead of "co64".
        #expect(Atoms.co64 == Atoms.fourCcToInt("co64"))

        func box(_ type: String, payload: Data = Data()) -> Data {
            var out = Data()
            var size = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
            out.append(contentsOf: type.utf8)
            out.append(payload)
            return out
        }

        let ftyp = box("ftyp", payload: Data("M4A \0\0\0\0".utf8))
        let moovPayload = Data(repeating: 0x00, count: 16)
        let moov = box("moov", payload: moovPayload)
        let mdat = box("mdat", payload: Data(repeating: 0xAB, count: 64))

        // Truncated header -> .needMore (must NOT falsely report .optimized).
        let partialChecker = Mp4Restructure()
        #expect(try partialChecker.checkIsOptimized(data: ftyp.prefix(10)) == .needMore)

        // Fast-start [ftyp][moov][mdat] -> .optimized.
        let fastStartChecker = Mp4Restructure()
        #expect(try fastStartChecker.checkIsOptimized(data: ftyp + moov + mdat) == .optimized)

        // Non-optimized [ftyp][mdat][moov] -> .needsRestructure with moovOffset == ftyp.count + mdat.count.
        let tailMoovChecker = Mp4Restructure()
        let state = try tailMoovChecker.checkIsOptimized(data: ftyp + mdat)
        #expect(state == .needsRestructure(Mp4OptimizeInfo(moovOffset: ftyp.count + mdat.count)))

        // Invalid atom size < 8 throws instead of infinite looping.
        let badSizeChecker = Mp4Restructure()
        var corrupt = Data()
        var badSize = UInt32(4).bigEndian
        withUnsafeBytes(of: &badSize) { corrupt.append(contentsOf: $0) }
        corrupt.append(contentsOf: "ftyp".utf8)
        #expect(throws: Mp4RestructureError.self) {
            _ = try badSizeChecker.checkIsOptimized(data: corrupt)
        }

        // Verify co64 big-endian offset patching in restructureMoov.
        var co64Payload = Data([0, 0, 0, 0]) // version + flags
        var entryCount = UInt32(1).bigEndian
        withUnsafeBytes(of: &entryCount) { co64Payload.append(contentsOf: $0) }
        var originalOffset = UInt64(1000).bigEndian
        withUnsafeBytes(of: &originalOffset) { co64Payload.append(contentsOf: $0) }
        let co64Box = box("co64", payload: co64Payload)
        let moovWithCo64 = box("moov", payload: co64Box)

        let (initialData, mdatOffset) = try tailMoovChecker.restructureMoov(data: moovWithCo64)
        #expect(mdatOffset == ftyp.count)
        let patchedMoov = initialData.dropFirst(ftyp.count)
        // Layout inside moov: [8-byte moov header][8-byte co64 header][4-byte ver/flags][4-byte count][8-byte offset]
        let offsetSlice = patchedMoov.dropFirst(24).prefix(8)
        let patchedOffset = offsetSlice.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        #expect(patchedOffset == UInt64(1000 + moovWithCo64.count))
    }

    @Test func krcDecryptorStreamsSmallAndMultiChunkPayloads() throws {
        let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47,
                            0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]
        func encodeKRC(_ text: String) throws -> String {
            let raw = Array(text.utf8)
            var destLen = compressBound(uLong(raw.count))
            var compressed = [UInt8](repeating: 0, count: Int(destLen))
            let status = raw.withUnsafeBufferPointer { src in
                compressed.withUnsafeMutableBufferPointer { dst in
                    compress(dst.baseAddress!, &destLen, src.baseAddress!, uLong(raw.count))
                }
            }
            #expect(status == Z_OK)
            var payload = Data("krc1".utf8)
            for i in 0..<Int(destLen) {
                payload.append(compressed[i] ^ key[i % key.count])
            }
            return payload.base64EncodedString()
        }

        // Small lyric (< 16 KB chunk)
        let smallText = "[0,1000]<0,500,0>Hello <500,500,0>World\n"
        #expect(KRCDecryptor.decrypt(try encodeKRC(smallText)) == smallText)

        // Large lyric (> 32 KB, spans multiple 16 KB inflate chunks)
        let largeText = String(repeating: "[1000,2000]<0,1000,0>测试歌词多块解压验证\n", count: 1_200)
        #expect(largeText.utf8.count > 32 * 1024)
        #expect(KRCDecryptor.decrypt(try encodeKRC(largeText)) == largeText)

        // Invalid inputs return nil cleanly
        #expect(KRCDecryptor.decrypt("not-base64!!!") == nil)
        #expect(KRCDecryptor.decrypt(Data("bad!".utf8).base64EncodedString()) == nil)
    }
}
