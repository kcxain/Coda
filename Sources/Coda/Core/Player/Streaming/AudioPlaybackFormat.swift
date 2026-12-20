// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX a41ea0e1 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
@preconcurrency import AVFoundation
import os

enum AudioPlaybackFormat {
    private static let hiResQualityHints: Set<String> = ["hires", "jymaster", "jyeffect", "sky"]

    /// Small bounded cache of probed QMC FLAC stream formats so replays, seeks,
    /// and AutoMix preloads do not repeat the 4 KB HTTP Range probe.
    private final class QMCHeaderFormatCache: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[(key: String, sampleRate: Double, channels: UInt32)]>(initialState: [])
        private let capacity = 32

        func get(_ key: String) -> (sampleRate: Double, channels: UInt32)? {
            lock.withLock { entries in
                guard let idx = entries.firstIndex(where: { $0.key == key }) else { return nil }
                let item = entries.remove(at: idx)
                entries.append(item)
                return (item.sampleRate, item.channels)
            }
        }

        func set(_ key: String, sampleRate: Double, channels: UInt32) {
            lock.withLock { entries in
                entries.removeAll { $0.key == key }
                entries.append((key, sampleRate, channels))
                if entries.count > capacity {
                    entries.removeFirst(entries.count - capacity)
                }
            }
        }
    }

    private static let qmcHeaderCache = QMCHeaderFormatCache()

    static func load(from url: URL, qualityHint: String? = nil) async -> AVAudioFormat? {
        if url.isFileURL {
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let format = file.processingFormat
            if let layout = format.channelLayout {
                return AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: format.sampleRate,
                    interleaved: true,
                    channelLayout: layout
                )
            }
            return AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: format.sampleRate,
                channels: format.channelCount,
                interleaved: true
            )
        }

        if ContentDecryption.scheme(of: url) == .qmc,
           let ekey = EncryptedAudio.key(in: url), !ekey.isEmpty,
           let decryptor = try? QMCDecryptor(ekey: ekey) {
            let remoteURL = ContentDecryption.remote(url)
            let cacheKey = "\(remoteURL.host ?? "")\(remoteURL.path)#\(ekey)"
            if let cached = qmcHeaderCache.get(cacheKey) {
                return AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: cached.sampleRate,
                    channels: cached.channels,
                    interleaved: true
                )
            }
            if let header = await EncryptedAudio.probeQMCStart(remoteURL, decryptor: decryptor),
               let info = flacStreamInfo(from: header),
               info.sampleRate > 0, (1...2).contains(info.channels) {
                qmcHeaderCache.set(cacheKey, sampleRate: info.sampleRate, channels: info.channels)
                return AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: info.sampleRate,
                    channels: info.channels,
                    interleaved: true
                )
            }
            return defaultRemoteFormat(for: remoteURL, qualityHint: qualityHint)
        }

        if ContentDecryption.scheme(of: url) == .qishui {
            let context: EncryptedAudio.QishuiStreamContext?
            if let cached = EncryptedAudio.cachedQishuiStream(for: url) {
                context = cached
            } else {
                context = await EncryptedAudio.resolveQishuiStream(for: url)
            }
            if let info = context?.decryptor.audioFormatInfo,
               info.sampleRate > 0, (1...2).contains(info.channels) {
                return AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: info.sampleRate,
                    channels: info.channels,
                    interleaved: true
                )
            }
            return defaultRemoteFormat(for: url, qualityHint: qualityHint)
        }

        // Skip headerless AVURLAsset probes on remote URLs (they stall or 403 on
        // Bilibili / YouTube Music / QQ CDNs and add a wasted HTTP round-trip).
        return defaultRemoteFormat(for: url, qualityHint: qualityHint)
    }

    static func defaultRemoteFormat(for url: URL, qualityHint: String? = nil) -> AVAudioFormat? {
        let isHiRes = qualityHint.map { hiResQualityHints.contains($0.lowercased()) } == true
            || url.pathExtension.lowercased() == "flac"
        let sampleRate: Double = isHiRes ? 96_000 : 48_000
        return AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: true
        )
    }

    /// Reads sample rate and channel count from a decrypted FLAC header
    /// (looking past a leading ID3v2 tag if present).
    static func flacStreamInfo(from data: Data) -> (sampleRate: Double, channels: UInt32)? {
        var bytes = [UInt8](data)
        if let tagEnd = AudioContainer.id3End(bytes) {
            guard bytes.count >= tagEnd + 42 else { return nil }
            bytes = Array(bytes[tagEnd...])
        }
        guard bytes.count >= 42,
              bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 else { return nil }
        var offset = 4
        while offset + 4 <= bytes.count {
            let header = bytes[offset]
            let isLast = (header & 0x80) != 0
            let type = header & 0x7F
            let length = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            if type == 0, length >= 18, offset + 18 <= bytes.count {
                let b10 = UInt32(bytes[offset + 10])
                let b11 = UInt32(bytes[offset + 11])
                let b12 = UInt32(bytes[offset + 12])
                let sampleRate = (b10 << 12) | (b11 << 4) | (b12 >> 4)
                let channels = ((b12 >> 1) & 0x07) + 1
                guard sampleRate > 0 else { return nil }
                return (Double(sampleRate), channels)
            }
            offset += length
            if isLast { break }
        }
        return nil
    }
}

