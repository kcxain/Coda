import Foundation

/// Metadata and segment seek table extracted from the start of a fragmented MP4
/// (ISO BMFF `fMP4` / DASH `.m4s` / `.m4a` with `mvex` + `moof` fragments).
///
/// Why this exists:
/// 1. On fragmented MP4 (e.g. Bilibili Hi-Res FLAC `30251`, Bilibili DASH AAC,
///    YouTube Music DASH MP4), Apple's `AudioFileStream` reports
///    `kAudioFileStreamProperty_PacketTableInfo.mNumberValidFrames` for ONLY
///    the first fragment (~5 seconds). Clamping rendered frames or track
///    duration to that single-fragment count truncates playback at 5 seconds.
/// 2. Preserving the tiny `[ftyp][moov]` init segment (~1 KB) plus the `sidx`
///    fragment offset table allows instant sub-second seeking to any timestamp
///    in multi-hour streams via HTTP Range requests without downloading from
///    byte 0.
struct MP4FragmentedStreamInfo: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        /// Playback time in seconds at the start of this `moof` fragment.
        let time: Double
        /// Exact byte offset of the `moof` box from byte 0 of the stream.
        let byteOffset: Int64
    }

    enum ParseResult: Equatable {
        /// More bytes from the start of the stream are needed (`isFragmented` is true
        /// as soon as `moov` with `mvex` has been parsed, even while `sidx` is still arriving).
        case needMore(isFragmented: Bool)
        /// Not a fragmented MP4 stream.
        case unavailable
        /// Confirmed fragmented MP4 (with optional `sidx` duration & seek points).
        case fragmented(MP4FragmentedStreamInfo)
    }

    /// The `[ftyp][moov]` header prefix needed to re-initialize `AudioFileStream`
    /// before feeding bytes starting at an arbitrary `moof` offset.
    let initSegment: Data
    /// Exact total duration from `sidx` (seconds), or nil if no `sidx` box was present.
    let duration: Double?
    /// Ordered fragment seek points parsed from `sidx`.
    let points: [Point]

    static let maximumHeaderBytes = 512 * 1024

    func point(atOrBefore targetTime: Double) -> Point? {
        guard !points.isEmpty else { return nil }
        let clamped = max(targetTime, 0)
        var lo = 0
        var hi = points.count - 1
        var best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if points[mid].time <= clamped {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return points[best]
    }

    static func parse(_ data: Data) -> ParseResult {
        data.withUnsafeBytes { raw in
            let count = min(raw.count, maximumHeaderBytes)
            guard count >= 8, let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return raw.count >= maximumHeaderBytes ? .unavailable : .needMore(isFragmented: false)
            }
            let bytes = UnsafeBufferPointer(start: base, count: count)

            // First top-level box must be `ftyp`.
            guard fourCC(bytes, at: 4) == 0x6674_7970 else { return .unavailable } // "ftyp"

            var offset = 0
            var initEnd = 0
            var hasMoov = false
            var hasMvex = false
            var sidxDuration: Double?
            var sidxPoints: [Point] = []

            while offset + 8 <= count {
                let rawSize = u32(bytes, at: offset)
                let boxType = fourCC(bytes, at: offset + 4)
                var headerSize = 8
                let boxSize: Int
                if rawSize == 1 {
                    guard offset + 16 <= count else {
                        return count >= maximumHeaderBytes ? .unavailable : .needMore(isFragmented: hasMvex)
                    }
                    let extSize = u64(bytes, at: offset + 8)
                    guard extSize >= 16, extSize <= UInt64(Int.max) else { return .unavailable }
                    boxSize = Int(extSize)
                    headerSize = 16
                } else if rawSize == 0 {
                    // Box extends to EOF: only valid once we already hit `mdat`/`moof`.
                    if boxType == 0x6D6F_6F66 { // "moof"
                        return hasMoov && initEnd > 0
                            ? .fragmented(MP4FragmentedStreamInfo(
                                initSegment: Data(bytes[0..<initEnd]),
                                duration: sidxDuration,
                                points: sidxPoints))
                            : .unavailable
                    }
                    return .unavailable
                } else {
                    guard rawSize >= 8 else { return .unavailable }
                    boxSize = Int(rawSize)
                }

                // As soon as we reach the first media box, decide cleanly.
                if boxType == 0x6D6F_6F66 { // "moof"
                    guard hasMoov, initEnd > 0 else { return .unavailable }
                    return .fragmented(MP4FragmentedStreamInfo(
                        initSegment: Data(bytes[0..<initEnd]),
                        duration: sidxDuration,
                        points: sidxPoints))
                }
                if boxType == 0x6D64_6174 { // "mdat"
                    if hasMoov && hasMvex && initEnd > 0 {
                        return .fragmented(MP4FragmentedStreamInfo(
                            initSegment: Data(bytes[0..<initEnd]),
                            duration: sidxDuration,
                            points: sidxPoints))
                    }
                    return .unavailable
                }

                let boxEnd = offset + boxSize
                if boxEnd > count {
                    if count >= maximumHeaderBytes {
                        // Already confirmed fragmented via `mvex` even if `sidx` exceeded cap.
                        if hasMoov && hasMvex && initEnd > 0 {
                            return .fragmented(MP4FragmentedStreamInfo(
                                initSegment: Data(bytes[0..<initEnd]),
                                duration: sidxDuration,
                                points: sidxPoints))
                        }
                        return .unavailable
                    }
                    return .needMore(isFragmented: hasMvex)
                }

                if boxType == 0x6D6F_6F76 { // "moov"
                    hasMoov = true
                    initEnd = boxEnd
                    hasMvex = containerHasChild(bytes, from: offset + headerSize, end: boxEnd, childType: 0x6D76_6578) // "mvex"
                } else if boxType == 0x7369_6478 { // "sidx"
                    if let parsed = parseSIDX(bytes, bodyStart: offset + headerSize, boxEnd: boxEnd) {
                        sidxDuration = parsed.duration
                        sidxPoints = parsed.points
                    }
                }

                offset = boxEnd
            }

            if count >= maximumHeaderBytes {
                if hasMoov && hasMvex && initEnd > 0 {
                    return .fragmented(MP4FragmentedStreamInfo(
                        initSegment: Data(bytes[0..<initEnd]),
                        duration: sidxDuration,
                        points: sidxPoints))
                }
                return .unavailable
            }
            return .needMore(isFragmented: hasMvex)
        }
    }

    private static func containerHasChild(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        end: Int,
        childType: UInt32
    ) -> Bool {
        var cursor = start
        while cursor + 8 <= end {
            let rawSize = u32(bytes, at: cursor)
            let type = fourCC(bytes, at: cursor + 4)
            if type == childType { return true }
            let size: Int
            if rawSize == 1 {
                guard cursor + 16 <= end else { return false }
                let ext = u64(bytes, at: cursor + 8)
                guard ext >= 16, ext <= UInt64(end - cursor) else { return false }
                size = Int(ext)
            } else {
                guard rawSize >= 8, Int(rawSize) <= end - cursor else { return false }
                size = Int(rawSize)
            }
            cursor += size
        }
        return false
    }

    private static func parseSIDX(
        _ bytes: UnsafeBufferPointer<UInt8>,
        bodyStart: Int,
        boxEnd: Int
    ) -> (duration: Double, points: [Point])? {
        guard bodyStart + 12 <= boxEnd else { return nil }
        let version = bytes[bodyStart]
        let timescale = u32(bytes, at: bodyStart + 8)
        guard timescale > 0 else { return nil }

        let firstOffset: UInt64
        var cursor: Int
        if version == 0 {
            guard bodyStart + 24 <= boxEnd else { return nil }
            firstOffset = UInt64(u32(bytes, at: bodyStart + 16))
            cursor = bodyStart + 20
        } else if version == 1 {
            guard bodyStart + 32 <= boxEnd else { return nil }
            firstOffset = u64(bytes, at: bodyStart + 20)
            cursor = bodyStart + 28
        } else {
            return nil
        }

        // 2 reserved bytes + 2-byte reference_count
        let refCount = Int(u16(bytes, at: cursor + 2))
        cursor += 4
        guard refCount > 0, cursor + refCount * 12 <= boxEnd else { return nil }

        var points: [Point] = []
        points.reserveCapacity(refCount)
        var runningOffset = Int64(boxEnd) + Int64(firstOffset)
        var accumulatedTicks: UInt64 = 0
        let scale = Double(timescale)

        for _ in 0..<refCount {
            let word0 = u32(bytes, at: cursor)
            let refType = (word0 >> 31) & 1
            let refSize = Int64(word0 & 0x7FFF_FFFF)
            let subDuration = u32(bytes, at: cursor + 4)
            cursor += 12
            guard refSize > 0 else { return nil }
            if refType == 0 {
                points.append(Point(time: Double(accumulatedTicks) / scale, byteOffset: runningOffset))
                accumulatedTicks += UInt64(subDuration)
            }
            runningOffset += refSize
        }

        guard !points.isEmpty, accumulatedTicks > 0 else { return nil }
        return (Double(accumulatedTicks) / scale, points)
    }

    @inline(__always)
    private static func u16(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> UInt16 {
        (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }

    @inline(__always)
    private static func u32(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    @inline(__always)
    private static func u64(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> UInt64 {
        (UInt64(u32(b, at: i)) << 32) | UInt64(u32(b, at: i + 4))
    }

    @inline(__always)
    private static func fourCC(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> UInt32 {
        u32(b, at: i)
    }
}

/// Incremental header collector fed with the initial bytes of a stream (mirrors `FLACSeekTableCollector`).
struct MP4FragmentedStreamCollector {
    private var buffer = Data()
    private(set) var isCollecting = true
    private(set) var isFragmented = false
    private(set) var info: MP4FragmentedStreamInfo?

    mutating func append(_ chunk: Data) {
        guard isCollecting, !chunk.isEmpty else { return }
        let remaining = MP4FragmentedStreamInfo.maximumHeaderBytes - buffer.count
        if remaining > 0 {
            buffer.append(chunk.prefix(remaining))
        }
        switch MP4FragmentedStreamInfo.parse(buffer) {
        case .needMore(let detectedFragmented):
            if detectedFragmented { isFragmented = true }
            if buffer.count >= MP4FragmentedStreamInfo.maximumHeaderBytes {
                abandon()
            }
        case .unavailable:
            abandon()
        case .fragmented(let parsed):
            isFragmented = true
            info = parsed
            isCollecting = false
            buffer.removeAll(keepingCapacity: false)
        }
    }

    mutating func abandon() {
        isCollecting = false
        buffer.removeAll(keepingCapacity: false)
    }
}
