import Foundation
import zlib

/// KuGou's KRC lyric container: base64 → `krc1` magic → fixed-key XOR → zlib.
enum KRCDecryptor {
    private static let magic: [UInt8] = [0x6b, 0x72, 0x63, 0x31]
    private static let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]

    private static let maximumDecompressedBytes = 4 * 1024 * 1024
    private static let inflateChunkSize = 16 * 1024

    /// The KRC text, or nil when `base64` is not a KRC container.
    /// Uses streaming chunked zlib inflate (16 KB scratch buffer) instead of a
    /// fixed 4 MB heap allocation per lyric decrypt.
    static func decrypt(_ base64: String) -> String? {
        guard let data = Data(base64Encoded: base64), data.starts(with: magic) else { return nil }
        let compressed = data.dropFirst(4).enumerated().map { $0.element ^ key[$0.offset % key.count] }
        guard !compressed.isEmpty else { return nil }

        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(max(compressed.count * 4, 4_096), 65_536))
        var chunk = [UInt8](repeating: 0, count: inflateChunkSize)

        let status: Int32 = compressed.withUnsafeBufferPointer { input in
            guard let inputBase = input.baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer(mutating: inputBase)
            stream.avail_in = uInt(input.count)

            var result: Int32 = Z_OK
            while result == Z_OK {
                result = chunk.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(inflateChunkSize)
                    let step = inflate(&stream, Z_NO_FLUSH)
                    let produced = inflateChunkSize - Int(stream.avail_out)
                    if produced > 0, let outBase = out.baseAddress {
                        output.append(outBase, count: produced)
                    }
                    return step
                }
                if output.count > maximumDecompressedBytes {
                    return Z_MEM_ERROR
                }
                if result == Z_BUF_ERROR && stream.avail_in == 0 {
                    break
                }
            }
            return result
        }
        guard status == Z_STREAM_END else { return nil }
        return String(data: output, encoding: .utf8)
    }
}

/// Kuwo / Bodian `lrcx` word timing: each word's `<a,b>` pair is obfuscated
/// with factors stored as an octal `[kuwo:NN]` tag:
/// start = |a+b|/(2·s), duration = |a−b|/(2·d).
enum LRCXTiming {
    /// The factors of a lyric, from its `[kuwo:NN]` tag (11 when absent).
    static func factors(in content: String) -> Int {
        content.firstMatch(of: #/\[kuwo:([0-7]+)\]/#).flatMap { Int($0.output.1, radix: 8) } ?? 11
    }

    static func decode(_ a: Int, _ b: Int, factors: Int) -> (start: Int, duration: Int)? {
        let startFactor = factors / 10, durationFactor = factors % 10
        guard startFactor != 0, durationFactor != 0 else { return nil }
        return (abs((a + b) / (2 * startFactor)), abs((a - b) / (2 * durationFactor)))
    }

    static func lyricResponse(_ content: String) -> LyricResponse {
        let factors = factors(in: content)
        var lrc: [String] = [], translation: [String] = [], yrc: [String] = []
        var seenTimes = Set<Int>()
        var wordTiming = true
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let head = line.firstMatch(of: #/^\[(\d+):(\d+(?:\.\d+)?)\]/#),
                  let minutes = Int(head.output.1), let seconds = Double(head.output.2) else { continue }
            let start = minutes * 60_000 + Int((seconds * 1000).rounded())
            let body = String(line[head.range.upperBound...])
            let words = body.matches(of: #/<(-?\d+),(-?\d+)>([^<]*)/#)
            let plain = words.isEmpty ? body : words.map { String($0.output.3) }.joined()
            let stamp = String(line[head.range])
            // A repeated timestamp carries that line's translation.
            if !seenTimes.insert(start).inserted {
                if !plain.trimmingCharacters(in: .whitespaces).isEmpty { translation.append(stamp + plain) }
                continue
            }
            lrc.append(stamp + plain)
            guard wordTiming, !words.isEmpty else { if words.isEmpty && !plain.isEmpty { wordTiming = false }; continue }
            var timed: [String] = []
            var end = start
            for word in words {
                guard let a = Int(word.output.1), let b = Int(word.output.2),
                      let timing = decode(a, b, factors: factors) else { wordTiming = false; break }
                timed.append("(\(start + timing.start),\(timing.duration),0)\(word.output.3)")
                end = max(end, start + timing.start + timing.duration)
            }
            if wordTiming, !timed.isEmpty { yrc.append("[\(start),\(end - start)]\(timed.joined())") }
        }
        let text = lrc.joined(separator: "\n")
        let empty = LyricsParser.parseLRC(text).allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        return LyricResponse(lrc: .init(lyric: text), tlyric: translation.isEmpty ? nil : .init(lyric: translation.joined(separator: "\n")),
                             romalrc: nil, yrc: wordTiming && !yrc.isEmpty ? .init(lyric: yrc.joined(separator: "\n")) : nil,
                             ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: empty, uncollected: nil)
    }
}
