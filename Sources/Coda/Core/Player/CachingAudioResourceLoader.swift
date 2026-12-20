import Foundation
import UniformTypeIdentifiers

/// Pure file-type and cache-eligibility helpers shared by streaming cache
/// writers and queue prefetchers.
enum CachingAudioResourceLoader {
    static func fileExtension(for url: URL, contentType: String?) -> String? {
        let pathExtension = url.pathExtension.lowercased()
        if !pathExtension.isEmpty,
           pathExtension.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }),
           pathExtension.count <= 10 {
            return pathExtension
        }

        let normalizedContentType = contentType?.split(separator: ";", maxSplits: 1)
            .first?.lowercased()
        switch normalizedContentType {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg": return "ogg"
        default: return nil
        }
    }

    static func resourceContentType(for fileExtension: String) -> String? {
        guard let type = UTType(filenameExtension: fileExtension),
              !type.isDynamic,
              type.conforms(to: .audio) else { return nil }
        return type.identifier
    }

    static func canCache(contentLength: Int64, maximumSizeMB: Int) -> Bool {
        contentLength > 0 && contentLength <= Int64(max(maximumSizeMB, 0)) * 1_000_000
    }
}
