import AudioToolbox
import Foundation

enum AudioQualityCheck {
    static func bitrateBPS(_ value: Double) -> Double? {
        guard value.isFinite, value > 0 else { return nil }
        return value < 1000 ? value * 1000 : value
    }

    static func lossyTier(bitrate: Double?, fallback: AudioQuality? = nil) -> AudioQuality? {
        if let bitrate {
            if bitrate <= 128_000 { return .standard }
            if bitrate <= 192_000 { return .higher }
            return .exhigh
        }
        if let fallback, [.standard, .higher, .exhigh].contains(fallback) { return fallback }
        return nil
    }

    static func losslessTier(sampleRate: Double, bitDepth: Int) -> AudioQuality {
        // Match the existing Coda FLAC distinction above CD-class resolution.
        sampleRate > 48_000 || bitDepth > 16 ? .hires : .lossless
    }

    static func flacTier(header: Data) -> AudioQuality? {
        guard header.count >= 42 else { return nil }
        return header.withUnsafeBytes { raw -> AudioQuality? in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 else {
                return nil
            }
            var offset = 4
            while offset + 4 <= bytes.count {
                let h = bytes[offset]
                let isLast = (h & 0x80) != 0
                let blockType = h & 0x7F
                let len = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
                offset += 4
                if blockType == 0 && len >= 18 && offset + 18 <= bytes.count {
                    let b10 = Int(bytes[offset + 10])
                    let b11 = Int(bytes[offset + 11])
                    let b12 = Int(bytes[offset + 12])
                    let b13 = Int(bytes[offset + 13])
                    let sampleRate = (b10 << 12) | (b11 << 4) | (b12 >> 4)
                    let bitDepth = (((b12 & 0x01) << 4) | (b13 >> 4)) + 1
                    guard sampleRate > 0 else { return nil }
                    return losslessTier(sampleRate: Double(sampleRate), bitDepth: bitDepth)
                }
                offset += len
                if isLast { break }
            }
            return nil
        }
    }

    static func localLevel(url: URL, reported: String?) -> String? {
        guard let reported, let tier = AudioQuality(rawValue: reported),
              [.lossless, .hires].contains(tier) else { return reported }
        return localTier(url: url, bitrate: nil, fallback: tier)?.rawValue ?? reported
    }

    static func localBitrate(url: URL) -> Int? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        return bitrate(of: file)
    }

    private static func bitrate(of file: AudioFileID) -> Int? {
        var bitrate: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &bitrate) == noErr, bitrate > 0 else { return nil }
        return Int(bitrate)
    }

    static func localTier(url: URL, bitrate: Double?, fallback: AudioQuality) -> AudioQuality? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format) == noErr else { return nil }
        switch format.mFormatID {
        case kAudioFormatFLAC, kAudioFormatAppleLossless, kAudioFormatLinearPCM:
            let flagDepths: [UInt32: Int] = [1: 16, 2: 20, 3: 24, 4: 32]
            let depth = format.mBitsPerChannel > 0 ? Int(format.mBitsPerChannel) : flagDepths[format.mFormatFlags] ?? 0
            return losslessTier(sampleRate: format.mSampleRate, bitDepth: depth)
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEGLayer3, kAudioFormatOpus:
            let rate = Self.bitrate(of: file).map(Double.init) ?? bitrate
            return lossyTier(bitrate: rate, fallback: fallback) ?? .standard
        default: return nil
        }
    }
}
