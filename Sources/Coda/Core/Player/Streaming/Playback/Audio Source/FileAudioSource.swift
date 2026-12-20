//
//  Created by Dimitrios Chatzieleftheriou on 11/11/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation
import AVFoundation

final class FileAudioSource: NSObject, CoreAudioStreamSource {
    weak var delegate: AudioStreamSourceDelegate?

    var underlyingQueue: DispatchQueue

    var position: Int
    var length: Int

    var audioFileHint: AudioFileTypeID {
        audioFileType(fileExtension: url.pathExtension)
    }

    private var isMp4: Bool {
        audioFileHint == kAudioFileM4AType || audioFileHint == kAudioFileMPEG4Type
    }

    private var mp4IsAlreadyOptimized: Bool = false
    private var mp4HeaderBuffer = Data()
    private static let maximumMp4HeaderProbeBytes = 2 * 1024 * 1024
    private static let maximumMp4MoovTailBytes = 64 * 1024 * 1024

    private var seekOffset: Int

    private let url: URL
    private let fileManager: FileManager

    private var readSize: Int
    private var buffer: UnsafeMutablePointer<UInt8>
    private var inputStream: InputStream?

    private var mp4Restructure: Mp4Restructure

    init(url: URL,
         fileManager: FileManager = .default,
         underlyingQueue: DispatchQueue,
         readSize: Int = 64 * 1024)
    {
        self.url = url
        self.underlyingQueue = underlyingQueue
        self.fileManager = fileManager
        self.readSize = readSize
        self.mp4Restructure = Mp4Restructure()
        buffer = UnsafeMutablePointer.uint8pointer(of: readSize)
        seekOffset = 0
        position = 0
        length = 0
    }

    deinit {
        buffer.deallocate()
        mp4Restructure.clear()
        mp4HeaderBuffer.removeAll(keepingCapacity: false)
    }

    func close() {
        mp4HeaderBuffer.removeAll(keepingCapacity: false)
        guard let inputStream = inputStream else {
            return
        }
        CFReadStreamSetDispatchQueue(inputStream, nil)
        inputStream.close()
        inputStream.delegate = nil
    }

    // no-op
    func suspend() {}

    func resume() {
        guard let inputStream = inputStream else {
            return
        }
        CFReadStreamSetDispatchQueue(inputStream, underlyingQueue)
    }

    func seek(at offset: Int) {
        do {
            try performOpen(seek: offset)
        } catch {
            delegate?.errorOccurred(source: self, error: error)
        }
    }

    private func performOpen(seek seekOffset: Int) throws {
        mp4HeaderBuffer.removeAll(keepingCapacity: false)
        var reopened = false
        let status = inputStream?.streamStatus ?? .closed
        if status == .atEnd || status == .closed || status == .error {
            reopened = true
            close()
            try open()
        }

        var offset = seekOffset
        if isMp4, mp4Restructure.dataOptimized {
            offset = mp4Restructure.seekAdjusted(offset: seekOffset)
        }

        if inputStream?.setProperty(offset, forKey: .fileCurrentOffsetKey) == true {
            position = offset
        } else {
            position = 0
        }

        if !reopened {
            underlyingQueue.async { [weak self] in
                if self?.inputStream?.hasBytesAvailable == true {
                    self?.dataAvailable()
                }
            }
        }
    }

    private func dataAvailable() {
        guard let inputStream = inputStream else { return }
        let read = inputStream.read(buffer, maxLength: readSize)
        if read > 0 {
            let data = Data(bytes: buffer, count: read)
            if isMp4, !mp4IsAlreadyOptimized, !mp4Restructure.dataOptimized, position == mp4HeaderBuffer.count {
                mp4HeaderBuffer.append(data)
                position += read
                do {
                    switch try mp4Restructure.checkIsOptimized(data: mp4HeaderBuffer) {
                    case .needMore:
                        if mp4HeaderBuffer.count >= Self.maximumMp4HeaderProbeBytes {
                            let flushed = mp4HeaderBuffer
                            mp4HeaderBuffer.removeAll(keepingCapacity: false)
                            mp4IsAlreadyOptimized = true
                            delegate?.dataAvailable(source: self, data: flushed)
                        }
                    case .optimized:
                        let flushed = mp4HeaderBuffer
                        mp4HeaderBuffer.removeAll(keepingCapacity: false)
                        mp4IsAlreadyOptimized = true
                        delegate?.dataAvailable(source: self, data: flushed)
                    case let .needsRestructure(mp4OptimizeInfo):
                        mp4HeaderBuffer.removeAll(keepingCapacity: false)
                        try performMp4Restructure(inputStream: inputStream, mp4OptimizeInfo: mp4OptimizeInfo)
                    }
                } catch {
                    mp4HeaderBuffer.removeAll(keepingCapacity: false)
                    delegate?.errorOccurred(source: self, error: error)
                }
            } else {
                delegate?.dataAvailable(source: self, data: data)
                position += read
            }
        } else {
            if !mp4HeaderBuffer.isEmpty {
                let flushed = mp4HeaderBuffer
                mp4HeaderBuffer.removeAll(keepingCapacity: false)
                mp4IsAlreadyOptimized = true
                delegate?.dataAvailable(source: self, data: flushed)
            }
            position = getCurrentOffsetFromStream()
        }
    }

    func performMp4Restructure(inputStream: InputStream, mp4OptimizeInfo: Mp4OptimizeInfo) throws {
        guard mp4OptimizeInfo.moovOffset >= 0,
              length == 0 || mp4OptimizeInfo.moovOffset < length else {
            throw Mp4RestructureError.invalidOffset
        }
        let expectedTail = length > mp4OptimizeInfo.moovOffset ? (length - mp4OptimizeInfo.moovOffset) : 0
        guard expectedTail <= Self.maximumMp4MoovTailBytes else {
            throw Mp4RestructureError.invalidAtomSize
        }
        guard inputStream.setProperty(mp4OptimizeInfo.moovOffset, forKey: .fileCurrentOffsetKey) else {
            delegate?.errorOccurred(source: self, error: inputStream.streamError ?? AudioSystemError.playerStartError)
            return
        }
        // Read only the trailing moov section after mdat in bounded chunks — never allocate mdatSize bytes.
        var tailData = Data()
        if expectedTail > 0 { tailData.reserveCapacity(expectedTail) }
        while tailData.count < Self.maximumMp4MoovTailBytes {
            let chunkMax = min(readSize, Self.maximumMp4MoovTailBytes - tailData.count)
            let moovRead = inputStream.read(buffer, maxLength: chunkMax)
            if moovRead > 0 {
                tailData.append(buffer, count: moovRead)
            } else {
                break
            }
        }
        guard !tailData.isEmpty else {
            delegate?.errorOccurred(source: self, error: AudioSystemError.playerStartError)
            return
        }
        let moovData = try mp4Restructure.restructureMoov(data: tailData)
        delegate?.dataAvailable(source: self, data: moovData.initialData)
        if !inputStream.setProperty(moovData.mdatOffset, forKey: .fileCurrentOffsetKey) {
            delegate?.errorOccurred(source: self, error: AudioSystemError.playerStartError)
        } else {
            position = moovData.mdatOffset
        }
    }

    private func open() throws {
        guard let inputStream = InputStream(url: url) else {
            throw AudioSystemError.playerStartError
        }
        self.inputStream = inputStream
        CFReadStreamSetDispatchQueue(inputStream, underlyingQueue)
        inputStream.delegate = self
        inputStream.open()

        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        length = (attributes[.size] as? Int) ?? 0
    }

    private func getCurrentOffsetFromStream() -> Int {
        guard let stream = inputStream else {
            return 0
        }
        return (stream.property(forKey: .fileCurrentOffsetKey) as? Int) ?? 0
    }
}

extension FileAudioSource: StreamDelegate {
    func stream(_: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasBytesAvailable:
            dataAvailable()
        case .endEncountered:
            delegate?.endOfFileOccurred(source: self)
        case .errorOccurred:
            delegate?.errorOccurred(source: self, error: AudioPlayerError.codecError)
        default:
            break
        }
    }
}
