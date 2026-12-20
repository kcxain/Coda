import Combine
import CoreGraphics
import SwiftUI

/// Shares the current track artwork and palette between app surfaces.
@MainActor
final class NowPlayingArtworkStore: ObservableObject {
    typealias ImageLoader = (URL, @escaping ImageCache.CachedImageHandler) async -> PlatformImage?

    private static let previewDimension = 256
    private static let fullDimension = 1536

    @Published private(set) var colors: ArtworkColors = .fallback
    @Published private(set) var artwork: PlatformImage?
    @Published private(set) var trackID: Int?

    private struct Request: Equatable {
        let trackID: Int
        let artworkURL: String
        let imageURL: URL
        let dimension: Int
    }

    private let imageLoader: ImageLoader
    private let observesPresentation: Bool
    private var request: Request?
    private var loadTask: Task<Void, Never>?
    private var paletteTask: Task<Void, Never>?
    private var shrinkTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var artworkURL: String?
    private var artworkIsNeeded = false
    private var showsFullScreenArtwork = false
    private var loadedDimension: Int?

    init(
        player: PlayerService?,
        imageLoader: @escaping ImageLoader = { url, onCachedImage in
            await ImageCache.shared.image(for: url, onCachedImage: onCachedImage)
        }
    ) {
        self.imageLoader = imageLoader
        self.observesPresentation = player != nil

        guard let player else { return }
        self.showsFullScreenArtwork = player.showNowPlaying
        player.$currentTrack
            .sink { [weak self] track in
                self?.update(trackID: track?.id, artworkURL: track?.album.picUrl)
            }
            .store(in: &cancellables)
        #if os(macOS)
        Publishers.CombineLatest(
            player.$showNowPlaying.removeDuplicates(),
            MainWindowVisibility.shared.$isVisible.removeDuplicates()
        )
        .map { $0 && $1 }
        .removeDuplicates()
        .dropFirst()
        .sink { [weak self] shown in
            self?.setFullScreenArtworkNeeded(shown)
        }
        .store(in: &cancellables)
        #endif
    }

    convenience init() {
        self.init(player: PlayerService.shared)
    }

    func update(trackID: Int?, artworkURL: String?) {
        guard self.trackID != trackID || self.artworkURL != artworkURL else { return }

        cancelArtworkLoad()
        self.trackID = trackID
        self.artworkURL = artworkURL
        loadedDimension = nil
        // Keep the visible artwork and tint until its replacement is ready.
        // Clearing a stopped queue still releases the previous track's assets.
        if trackID == nil {
            artwork = nil
            colors = .fallback
        }

        loadArtworkForCurrentTrack()
    }

    func setArtworkNeeded(_ artworkIsNeeded: Bool) {
        guard self.artworkIsNeeded != artworkIsNeeded else { return }
        self.artworkIsNeeded = artworkIsNeeded

        if artworkIsNeeded {
            loadArtworkForCurrentTrack()
        } else {
            cancelArtworkLoad()
            loadedDimension = nil
            artwork = nil
            colors = .fallback
        }
    }

    private var targetDimension: Int {
        guard observesPresentation else { return Self.fullDimension }
        #if os(iOS)
        // iOS NowPlayingView loads its own full-size cover; this store only drives ambient colors.
        return Self.previewDimension
        #else
        return showsFullScreenArtwork ? Self.fullDimension : Self.previewDimension
        #endif
    }

    #if os(macOS)
    private func setFullScreenArtworkNeeded(_ needed: Bool) {
        guard showsFullScreenArtwork != needed else { return }
        showsFullScreenArtwork = needed
        shrinkTask?.cancel()
        shrinkTask = nil

        if needed {
            if artworkIsNeeded, loadedDimension != Self.fullDimension {
                loadArtworkForCurrentTrack()
            }
            return
        }

        if request?.dimension == Self.fullDimension {
            loadTask?.cancel()
            loadTask = nil
            request = nil
            if artwork == nil { loadArtworkForCurrentTrack() }
        }
        guard loadedDimension == Self.fullDimension else { return }
        let url = artworkURL
        shrinkTask = Task { [weak self] in
            // Wait for Now Playing dismissal transition to finish before releasing the 1536px bitmap.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, !self.showsFullScreenArtwork, self.artworkURL == url else { return }
            self.shrinkTask = nil
            let small = url?.resizedImageURL(Self.previewDimension).flatMap { ImageCache.shared.cachedImage(for: $0) }
            self.artwork = small
            self.loadedDimension = small != nil ? Self.previewDimension : nil
        }
    }
    #endif

    private func loadArtworkForCurrentTrack() {
        guard artworkIsNeeded else { return }

        guard let trackID,
              let artworkURL,
              let imageURL = artworkURL.resizedImageURL(targetDimension) else {
            return
        }

        let request = Request(
            trackID: trackID,
            artworkURL: artworkURL,
            imageURL: imageURL,
            dimension: targetDimension
        )
        guard self.request != request else { return }
        loadTask?.cancel()
        self.request = request
        let imageLoader = imageLoader
        loadTask = Task { [weak self] in
            let image = await imageLoader(request.imageURL) { [weak self] preview in
                guard !Task.isCancelled, let self, self.request == request else { return }
                self.artwork = preview
                self.applyPalette(from: preview, cacheKey: request.artworkURL, request: request)
            }
            guard !Task.isCancelled,
                  let self,
                  self.request == request else {
                return
            }

            self.loadTask = nil
            guard let image else { return }
            self.artwork = image
            self.loadedDimension = request.dimension
            self.applyPalette(from: image, cacheKey: request.artworkURL, request: request)
        }
    }

    private func applyPalette(from image: PlatformImage, cacheKey: String, request: Request) {
        if let cached = ArtworkPalette.cached(for: cacheKey) {
            colors = cached
            return
        }
        guard let cgImage = image.cgImageRef else {
            colors = .fallback
            return
        }
        paletteTask?.cancel()
        paletteTask = Task.detached(priority: .utility) { [weak self] in
            let extracted = ArtworkPalette.extract(from: cgImage, cacheKey: cacheKey)
            await MainActor.run { [weak self] in
                guard let self, self.request == request else { return }
                self.paletteTask = nil
                self.colors = extracted
            }
        }
    }

    private func cancelArtworkLoad() {
        loadTask?.cancel()
        loadTask = nil
        paletteTask?.cancel()
        paletteTask = nil
        shrinkTask?.cancel()
        shrinkTask = nil
        request = nil
    }
}
