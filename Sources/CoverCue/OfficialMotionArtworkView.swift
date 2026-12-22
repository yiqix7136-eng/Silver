import AppKit
import AVFoundation
import SwiftUI
import WebKit

/// An optional, silent overlay for the official motion artwork on a public album page.
/// The caller keeps the static album cover underneath this view.
@MainActor
struct OfficialMotionArtworkView: View {
    let albumPageURL: URL?
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = OfficialMotionArtworkModel()

    var body: some View {
        MotionArtworkPlayerView(player: model.player)
            .opacity(model.isReady ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { updateArtwork() }
            .onChange(of: albumPageURL) { updateArtwork() }
            .onChange(of: isPlaying) { updateArtwork() }
            .onChange(of: reduceMotion) { updateArtwork() }
            .onDisappear { model.stop() }
    }

    private func updateArtwork() {
        model.update(albumPageURL: reduceMotion ? nil : albumPageURL, shouldPlay: isPlaying && !reduceMotion)
    }
}

@MainActor
final class OfficialMotionArtworkModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var isReady = false
    @Published private(set) var resolvedVideoURL: URL?

    let player: AVPlayer

    private struct CacheEntry {
        let sourceURL: URL?
        let expiresAt: Date
        let createdAt: Date
    }

    private static var cache: [URL: CacheEntry] = [:]
    private static let maximumCacheEntries = 128
    private static let sourceScript = #"""
    (() => {
        const artwork = document.querySelector('[data-testid="container-detail-header"] [data-testid="video-artwork"] amp-ambient-video.editorial-video--cover[src]');
        return {
            pageURL: window.location.href,
            source: artwork ? (artwork.getAttribute('src') || '') : ''
        };
    })()
    """#

    private var albumPageURL: URL?
    private var requestedAlbumID: String?
    private var shouldPlay = false
    private var generation = UUID()
    private var webView: WKWebView?
    private var lookupTask: Task<Void, Never>?
    private var lookupTimeoutTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var endedObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?

    override init() {
        player = AVPlayer()
        super.init()
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func update(albumPageURL: URL?, shouldPlay: Bool) {
        self.shouldPlay = shouldPlay
        let pageURL = albumPageURL.flatMap(Self.normalizedAlbumPageURL)
        guard pageURL != self.albumPageURL else {
            updatePlayback()
            return
        }

        reset()
        self.albumPageURL = pageURL
        guard let pageURL, let albumID = Self.albumID(in: pageURL) else { return }
        requestedAlbumID = albumID

        if let cached = Self.cache[pageURL], cached.expiresAt > Date() {
            if let sourceURL = cached.sourceURL {
                prepareVideo(sourceURL, generation: generation)
            }
            return
        }
        Self.cache.removeValue(forKey: pageURL)
        resolveOfficialArtwork(on: pageURL)
    }

    func stop() {
        shouldPlay = false
        reset()
        albumPageURL = nil
        requestedAlbumID = nil
    }

    private func reset() {
        generation = UUID()
        stopLookup()
        statusObservation?.invalidate()
        statusObservation = nil
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
        endedObserver = nil
        failedObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isReady = false
        resolvedVideoURL = nil
    }

    private func resolveOfficialArtwork(on pageURL: URL) {
        let requestGeneration = generation
        lookupTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.generation == requestGeneration else { return }
            self.beginWebLookup(on: pageURL)
        }
    }

    private func beginWebLookup(on pageURL: URL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // A desktop viewport lets the page create its normal album header while
        // the web view itself remains unattached to any window.
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        let requestGeneration = generation
        webView.load(URLRequest(url: pageURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 8))

        // A separate deadline also releases WebKit if an evaluation never completes.
        lookupTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            guard let self, self.generation == requestGeneration else { return }
            self.finishLookup(sourceURL: nil, generation: requestGeneration)
        }
        lookupTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == requestGeneration, let webView = self.webView else { return }
                let result = try? await webView.evaluateJavaScript(Self.sourceScript)
                guard !Task.isCancelled, self.generation == requestGeneration else { return }
                if let payload = result as? [String: Any],
                   let page = payload["pageURL"] as? String,
                   let currentURL = URL(string: page),
                   Self.normalizedAlbumPageURL(currentURL) != nil,
                   Self.albumID(in: currentURL) == self.requestedAlbumID,
                   let source = payload["source"] as? String,
                   let sourceURL = Self.validatedVideoURL(source) {
                    self.finishLookup(sourceURL: sourceURL, generation: requestGeneration)
                    return
                }
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            }
        }
    }

    private func finishLookup(sourceURL: URL?, generation requestGeneration: UUID) {
        guard generation == requestGeneration, let pageURL = albumPageURL else { return }
        Self.store(sourceURL, for: pageURL)
        stopLookup()
        if let sourceURL {
            prepareVideo(sourceURL, generation: requestGeneration)
        }
    }

    private func stopLookup() {
        lookupTask?.cancel()
        lookupTimeoutTask?.cancel()
        lookupTask = nil
        lookupTimeoutTask = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
    }

    private func prepareVideo(_ sourceURL: URL, generation requestGeneration: UUID) {
        guard generation == requestGeneration else { return }
        resolvedVideoURL = sourceURL
        let item = AVPlayerItem(url: sourceURL)
        item.preferredForwardBufferDuration = 3
        item.preferredPeakBitRate = 4_000_000
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        player.replaceCurrentItem(with: item)

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == requestGeneration, self.player.currentItem === item else { return }
                self.isReady = item.status == .readyToPlay
                self.updatePlayback()
            }
        }
        endedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == requestGeneration, self.player.currentItem === item else { return }
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == requestGeneration else { return }
                        self.updatePlayback()
                    }
                }
            }
        }
        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == requestGeneration else { return }
                self.isReady = false
                self.player.pause()
            }
        }
    }

    private func updatePlayback() {
        if shouldPlay && isReady {
            player.play()
        } else {
            player.pause()
        }
    }

    private static func normalizedAlbumPageURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "music.apple.com",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              albumID(in: url) != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.host = "music.apple.com"
        components.port = nil
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private static func albumID(in url: URL) -> String? {
        let components = url.pathComponents.filter { $0 != "/" }
        guard let albumIndex = components.firstIndex(of: "album"),
              (1...2).contains(components.count - albumIndex - 1),
              let identifier = components.last, !identifier.isEmpty,
              identifier.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return identifier
    }

    private static func validatedVideoURL(_ source: String) -> URL? {
        guard let url = URL(string: source),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              ["mvod.itunes.apple.com", "mvod-cdn.itunes.apple.com", "video.itunes.apple.com", "video-ssl.itunes.apple.com"].contains(host),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              ["m3u8", "mp4"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func store(_ sourceURL: URL?, for pageURL: URL) {
        let now = Date()
        cache = cache.filter { $0.value.expiresAt > now }
        cache[pageURL] = CacheEntry(
            sourceURL: sourceURL,
            expiresAt: now.addingTimeInterval(sourceURL == nil ? 600 : 86_400),
            createdAt: now
        )
        while cache.count > maximumCacheEntries,
              let oldest = cache.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
            cache.removeValue(forKey: oldest)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === self.webView,
              navigationAction.targetFrame?.isMainFrame == true,
              let url = navigationAction.request.url,
              Self.normalizedAlbumPageURL(url) != nil,
              Self.albumID(in: url) == requestedAlbumID else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard webView === self.webView,
              navigationResponse.isForMainFrame,
              let url = navigationResponse.response.url,
              Self.normalizedAlbumPageURL(url) != nil,
              Self.albumID(in: url) == requestedAlbumID else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    deinit {
        lookupTask?.cancel()
        lookupTimeoutTask?.cancel()
        statusObservation?.invalidate()
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
    }
}

private struct MotionArtworkPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> MotionArtworkLayerView {
        let view = MotionArtworkLayerView(frame: .zero)
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: MotionArtworkLayerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    static func dismantleNSView(_ nsView: MotionArtworkLayerView, coordinator: ()) {
        nsView.playerLayer.player = nil
    }
}

private final class MotionArtworkLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        playerLayer.isOpaque = false
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { return nil }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
