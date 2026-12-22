import AppKit
import AVFoundation
import Foundation
import ImageIO
import MusicKit
import Network
import iTunesLibrary

struct TrackInfo: Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
}

struct LibraryTrack: Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let duration: Double
    let trackNumber: Int
    let discNumber: Int
    let isCompilation: Bool
    let year: Int
    var localURL: URL? = nil
}

struct LibraryAlbum: Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let year: Int
    let tracks: [LibraryTrack]

    var artworkTrackID: String { tracks.first?.id ?? "" }
}

enum MusicStatus: Equatable, Sendable {
    case unavailable
    case permissionDenied
    case stopped
    case paused
    case playing
}

enum LibraryAccessIssue: Equatable {
    case invite, waiting, denied, restricted

    var message: String {
        switch self {
        case .invite: "请授权 Silver 读取 Apple Music 资料库。"
        case .waiting: "请在系统提示中完成授权，或前往系统设置检查 Silver 的权限。"
        case .denied: "请在「隐私与安全性 → 媒体与 Apple Music」中开启 Silver。"
        case .restricted: "macOS 限制了 Silver 读取 Apple Music 资料库。"
        }
    }
}

enum CoverDisplayMode: String, CaseIterable {
    case coverFlow
    case albumWall
}

enum PlaybackOrder: String, CaseIterable {
    case inOrder
    case shuffle
    case repeatOne

    var title: String {
        switch self {
        case .inOrder: "按顺序播放"
        case .shuffle: "随机播放"
        case .repeatOne: "单曲循环"
        }
    }

    var symbol: String {
        switch self {
        case .inOrder: "list.number"
        case .shuffle: "shuffle"
        case .repeatOne: "repeat.1"
        }
    }
}

@MainActor
final class MusicController: ObservableObject {
    @Published private(set) var track: TrackInfo?
    @Published private(set) var currentArtwork: NSImage?
    @Published private(set) var status: MusicStatus = .unavailable
    @Published private(set) var albums: [LibraryAlbum] = []
    @Published private(set) var albumArtwork: [String: NSImage] = [:]
    @Published private(set) var libraryLoading = false
    @Published private(set) var libraryAccessIssue: LibraryAccessIssue?
    @Published private(set) var libraryMessage: String?
    @Published private(set) var playbackMessage: String?
    @Published private(set) var isStartingPlayback = false
    @Published private(set) var controlActivity = 0
    @Published var position: Double = 0
    @Published var isSeeking = false
    @Published var searchText = ""
    @Published private(set) var selectedAlbumIndex = 0
    @Published private(set) var isCoverTransitioning = false
    @Published private(set) var isCoverFullscreen = false
    @Published private(set) var lyricsShowcaseAlbumID: String?
    @Published private(set) var displayedLyric: String?
    @Published private(set) var lyricLines: [String] = []
    @Published private(set) var currentLyricIndex: Int?
    @Published private(set) var lyricsAreTimed = false
    @Published private(set) var isWindowMinimized = false
    @Published private(set) var displayMode: CoverDisplayMode =
        CoverDisplayMode(rawValue: UserDefaults.standard.string(forKey: "CoverCueDisplayMode") ?? "") ?? .coverFlow
    @Published private(set) var playbackOrder: PlaybackOrder =
        PlaybackOrder(rawValue: UserDefaults.standard.string(forKey: "SilverPlaybackOrder") ?? "") ?? .inOrder

    private var timer: Timer?
    private var requestedArtworkSizes: [String: Int] = [:]
    private var loadedArtworkSizes: [String: Int] = [:]
    private var libraryArtworkMisses: [String: Date] = [:]
    private var catalogArtworkMisses: [String: Date] = [:]
    private var artworkMemoryCosts: [String: Int] = [:]
    private var artworkMemoryBytes = 0
    private var wallArtworkTaskIDs: Set<String> = []
    private var artworkTasks: [String: Task<Void, Never>] = [:]
    private var artworkRequestTokens: [String: UUID] = [:]
    private var wallPrefetchTask: Task<Void, Never>?
    private var coverTransitionTask: Task<Void, Never>?
    private var artworkOrder: [String] = []
    @Published private(set) var hiddenTrackCount = 0
    private var unavailable = UnavailableTracks()
    @Published private(set) var checkingCovers = false
    @Published private(set) var onlyWithCovers = UserDefaults.standard.object(forKey: "SilverOnlyWithCovers") as? Bool ?? true
    @Published private(set) var filteredCoverCount = 0
    private var previews: [String: NSImage] = [:]
    private var missingSources = Set<String>()
    private var syncTask: Task<Void, Never>?
    private var libraryObserver: NSObjectProtocol?
    private var lastLibraryCheck = Date.distantPast
    private var lastSnapshot: Set<LibraryTrack>?
    private var loadToken = UUID()
    private var libraryLoad: Task<Void, Never>?
    private var permissionRequest: Task<Void, Never>?
    private var firstPlaybackFailure: [String: Date] = [:]
    private var previewScan: Task<Void, Never>?
    private var allAlbums: [LibraryAlbum] = []
    private let network = NWPathMonitor()
    private var consecutiveSkips = 0
    private var musicTracks: [String: Track] = [:]
    private let player = ApplicationMusicPlayer.shared
    private var catalogPlaybackID: MusicItemID?
    private var systemMusicID: String?
    private var systemStartTask: Task<String?, Error>?
    private var systemMusicRefreshTask: Task<Void, Never>?
    private var lastSystemMusicPosition: Double = 0
    private let localPlayer = AVPlayer()
    private let localFileResolver = LocalMusicFileResolver()
    private var lyricCues: [LyricCue] = []
    private var lyricTask: Task<Void, Never>?
    private var localEndObserver: NSObjectProtocol?
    private var usingLocalPlayback = false
    private var localPlaybackEnded = false
    private var reportedLocalFailure = false
    private var nativePlayTask: Task<Void, Error>?
    private var playbackTask: Task<Void, Never>?
    private var catalogLookupTask: Task<Song?, Error>?
    private var playbackGeneration = 0
    private var playbackQueue: [LibraryTrack] = []
    private var shuffleHistory: [String] = []
    private var shuffleHistoryIndex = 0
    private var shuffleRemaining: [String] = []
    private var lastNativeStatus: MusicKit.MusicPlayer.PlaybackStatus = .stopped
    private var lastNativePlaybackTime: Double = 0
    private var userPausedNative = false
    private var completedGeneration = -1
    private var pendingPlayRequest: PlaybackRequest?
    private var pendingTransport: [TransportRequest] = []
    private var isShuttingDown = false

    private struct PlaybackRequest {
        let generation: Int
        let track: LibraryTrack
        let musicTrack: Track?
        let started = DispatchTime.now().uptimeNanoseconds
    }

    private struct PlaybackTimeout: LocalizedError {
        var errorDescription: String? { "Apple Music 播放连接超时。" }
    }

    private enum SystemMusicStart {
        case started, unavailable, permissionDenied, failed
    }

    private enum TransportCommand {
        case toggle
        case seek(Double)
    }

    private struct TransportRequest {
        let generation: Int
        let command: TransportCommand
    }

    private func scheduleLibrarySync() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2))
                while self?.libraryLoading == true { try await Task.sleep(for: .seconds(1)) }
            } catch { return }
            guard let self, !self.isShuttingDown, self.libraryAccessIssue == nil else { return }
            self.loadLibrary(automatic: true)
        }
    }

    init() {
        libraryObserver = DistributedNotificationCenter.default().addObserver(
            forName: .ITLibraryDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleLibrarySync() }
        }
        network.start(queue: DispatchQueue(label: "Silver.connectivity"))
        player.state.repeatMode = MusicKit.MusicPlayer.RepeatMode.none
        player.state.shuffleMode = .off
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    var isPlaying: Bool {
        if case .playing = status { return true }
        return false
    }

    var canControl: Bool { track != nil || selectedAlbum != nil }

    func noteControlInteraction() {
        controlActivity &+= 1
    }

    func setPlaybackOrder(_ order: PlaybackOrder) {
        guard playbackOrder != order else { return }
        playbackOrder = order
        UserDefaults.standard.set(order.rawValue, forKey: "SilverPlaybackOrder")
        if order == .shuffle, let track {
            resetShuffleHistory(startingAt: track.id)
        } else {
            shuffleHistory.removeAll()
            shuffleRemaining.removeAll()
            shuffleHistoryIndex = 0
        }
        noteControlInteraction()
    }

    func shutdown() {
        isShuttingDown = true
        timer?.invalidate()
        network.cancel()
        pendingPlayRequest = nil
        pendingTransport.removeAll()
        libraryLoad?.cancel()
        permissionRequest?.cancel()
        syncTask?.cancel()
        if let libraryObserver { DistributedNotificationCenter.default().removeObserver(libraryObserver) }
        previewScan?.cancel()
        nativePlayTask?.cancel()
        playbackTask?.cancel()
        systemStartTask?.cancel()
        catalogLookupTask?.cancel()
        systemMusicRefreshTask?.cancel()
        artworkTasks.values.forEach { $0.cancel() }
        wallPrefetchTask?.cancel()
        coverTransitionTask?.cancel()
        lyricTask?.cancel()
        stopLocalPlayback()
        player.stop()
    }

    var filteredAlbums: [LibraryAlbum] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return albums }
        return albums.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
                $0.artist.localizedCaseInsensitiveContains(searchText)
        }
    }

    var selectedAlbum: LibraryAlbum? {
        let list = filteredAlbums
        guard list.indices.contains(selectedAlbumIndex) else { return nil }
        return list[selectedAlbumIndex]
    }

    var totalTrackCount: Int {
        albums.reduce(0) { $0 + $1.tracks.count }
    }

    func refresh() {
        guard !isStartingPlayback, !isShuttingDown else { return }
        if let id = systemMusicID {
            refreshSystemMusic(id)
            return
        }
        if usingLocalPlayback {
            if localPlayer.currentItem?.status == .failed {
                status = .stopped
                if !reportedLocalFailure, let error = localPlayer.currentItem?.error {
                    reportedLocalFailure = true
                    writeTransportDiagnostic(phase: "local-play-failed", error: error)
                    playbackMessage = "这首歌曲的本地音频暂时无法播放。\n\n" + Self.errorDetails(error)
                }
            } else if localPlaybackEnded {
                status = .stopped
            } else {
                status = localPlayer.timeControlStatus == .paused ? .paused : .playing
            }
            let seconds = localPlayer.currentTime().seconds
            if !isSeeking, seconds.isFinite { position = max(0, seconds) }
            updateDisplayedLyric()
            return
        }
        if let song = currentQueueSong, song.id != catalogPlaybackID {
            let libraryID = libraryID(for: song)
            let current = TrackInfo(id: libraryID, title: song.title, artist: song.artistName,
                                    album: song.albumTitle ?? "", duration: song.duration ?? 0)
            if track != current {
                track = current
                beginLoadingLyricsForCurrentTrack()
                loadCurrentArtwork(from: song.artwork)
                if let index = filteredAlbums.firstIndex(where: { $0.tracks.contains(where: { $0.id == libraryID }) }) {
                    selectAlbum(at: index)
                    if lyricsShowcaseAlbumID != nil { lyricsShowcaseAlbumID = selectedAlbum?.id }
                }
            }
        }
        let nativeStatus = player.state.playbackStatus
        let nativeTime = player.playbackTime
        let duration = track?.duration ?? 0
        let reachedEnd = duration > 0 &&
            max(lastNativePlaybackTime, nativeTime.isFinite ? nativeTime : 0) >= max(0, duration - 3.5)
        let finishedNaturally = lastNativeStatus == .playing &&
            (nativeStatus == .stopped || nativeStatus == .paused) &&
            !userPausedNative && reachedEnd && completedGeneration != playbackGeneration
        if nativeStatus == .playing, nativeTime.isFinite {
            lastNativePlaybackTime = max(lastNativePlaybackTime, nativeTime)
        }
        lastNativeStatus = nativeStatus
        switch nativeStatus {
        case .playing: status = .playing
        case .paused, .interrupted: status = .paused
        default: status = .stopped
        }
        if !isSeeking, nativeTime.isFinite { position = nativeTime }
        updateDisplayedLyric()
        if finishedNaturally {
            completedGeneration = playbackGeneration
            handleNaturalCompletion()
        }
    }

    private var currentQueueSong: Song? {
        guard let entry = player.queue.currentEntry else { return nil }
        if let item = entry.item, case .song(let song) = item { return song }
        if let song = entry.transientItem as? Song { return song }
        if let item = entry.transientItem as? Track, case .song(let song) = item { return song }
        return nil
    }

    func openMediaPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media"),
           NSWorkspace.shared.open(url) { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestLibraryAccess() {
        guard permissionRequest == nil, !isShuttingDown else { return }
        libraryAccessIssue = .waiting
        permissionRequest = Task { [weak self] in
            _ = await MusicAuthorization.request()
            guard let self, !Task.isCancelled, !self.isShuttingDown else { return }
            self.permissionRequest = nil
            self.loadLibrary()
        }
    }

    private func applyLibraryAuthorization(_ authorization: MusicAuthorization.Status) {
        switch authorization {
        case .authorized:
            libraryAccessIssue = nil
        case .notDetermined:
            libraryAccessIssue = permissionRequest == nil ? .invite : .waiting
        case .denied:
            libraryAccessIssue = .denied
        case .restricted:
            libraryAccessIssue = .restricted
        @unknown default:
            libraryAccessIssue = .denied
        }
    }

    func recheckLibraryAccessOnActivation() {
        guard !libraryLoading, !isShuttingDown else { return }
        if libraryAccessIssue != nil {
            loadLibrary()
        } else if lastSnapshot != nil && Date().timeIntervalSince(lastLibraryCheck) > 30 {
            scheduleLibrarySync()
        } else if !allAlbums.isEmpty {
            let token = loadToken
            Task { [weak self] in
                let status = await Task.detached { MusicAuthorization.currentStatus }.value
                guard let self, self.loadToken == token, !self.isShuttingDown else { return }
                self.applyLibraryAuthorization(status)
            }
        }
    }

    func loadLibrary(automatic: Bool = false) {
        guard !libraryLoading, !isShuttingDown else { return }
        libraryLoad?.cancel()
        libraryLoading = true
        libraryMessage = nil
        let token = UUID()
        loadToken = token

        libraryLoad = Task { [weak self] in
            guard let self else { return }
            let watchdog = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, self.loadToken == token, self.libraryLoading else { return }
                self.loadToken = UUID()
                self.libraryLoading = false
                self.libraryLoad?.cancel()
                self.libraryLoad = nil
                self.libraryMessage = "读取资料库超时。请稍后重试。"
                Self.appendPlaybackLog("phase=library-load-timeout", error: nil)
            }
            defer { watchdog.cancel() }
            let authorization = await Task.detached { MusicAuthorization.currentStatus }.value
            guard self.loadToken == token, !Task.isCancelled else { return }
            Self.appendPlaybackLog("phase=access-check status=\(authorization)", error: nil)
            self.applyLibraryAuthorization(authorization)
            guard authorization == .authorized else {
                self.libraryLoading = false
                self.libraryLoad = nil
                if self.track == nil { self.status = .permissionDenied }
                return
            }
            do {
                var request = MusicLibraryRequest<Track>()
                request.limit = 10000
                let items: [Track]
                var nativeFailed = false
                do {
                    items = Array(try await request.response().items)
                } catch {
                    guard self.musicTracks.isEmpty else { throw error }
                    nativeFailed = true
                    items = []
                    Self.appendPlaybackLog("phase=music-kit-unavailable", error: error)
                }
                guard self.loadToken == token, !Task.isCancelled else { return }
                let nativeTracks = items.compactMap { item -> LibraryTrack? in
                    guard case .song(let song) = item else { return nil }
                    let album = song.albumTitle ?? ""
                    let relatedAlbum = song.albums?.first
                    let year = song.releaseDate.map { Calendar.current.component(.year, from: $0) } ?? 0
                    return LibraryTrack(
                        id: song.id.rawValue,
                        title: song.title,
                        artist: song.artistName,
                        album: album,
                        albumArtist: relatedAlbum?.artistName ?? song.artistName,
                        duration: song.duration ?? 0,
                        trackNumber: song.trackNumber ?? 0,
                        discNumber: song.discNumber ?? 0,
                        isCompilation: relatedAlbum?.isCompilation ?? false,
                        year: year
                    )
                }
                let inventory = try? await self.localFileResolver.inventory(nativeTracks)
                guard self.loadToken == token, !Task.isCancelled, !self.isShuttingDown else { return }
                if inventory == nil && (nativeTracks.isEmpty || self.lastSnapshot?.contains(where: { $0.localURL != nil }) == true) {
                    throw CocoaError(.fileReadUnknown)
                }
                let libraryTracks = inventory?.tracks ?? nativeTracks
                if nativeFailed && libraryTracks.isEmpty { throw CocoaError(.fileReadUnknown) }
                let sources = inventory?.sources ?? [:]
                let snapshot = Set(libraryTracks)
                self.lastLibraryCheck = Date()
                if automatic && snapshot == self.lastSnapshot {
                    self.libraryLoading = false
                    self.libraryLoad = nil
                    return
                }
                self.lastSnapshot = snapshot
                self.musicTracks = Dictionary(items.compactMap { item in
                    guard case .song = item else { return nil }
                    return (item.id.rawValue, item)
                }, uniquingKeysWith: { first, _ in first })
                self.previewScan?.cancel()
                self.missingSources.removeAll()
                guard !self.isShuttingDown else { return }
                self.allAlbums = Self.groupAlbums(from: libraryTracks)
                if !automatic { self.searchText = "" }
                let validAlbums = Set(self.allAlbums.map(\.id))
                self.previews = self.previews.filter { validAlbums.contains($0.key) }
                let artwork = self.musicTracks.values.filter { $0.artwork != nil }.count
                Self.appendPlaybackLog("phase=library-loaded total=\(libraryTracks.count) artwork=\(artwork)", error: nil)
                self.missingSources = Set(libraryTracks.compactMap { track -> String? in
                    guard let item = self.musicTracks[track.id], sources[track.id] != .local,
                          track.id != self.track?.id, CatalogSongLookup.catalogID(from: item.url) == nil else { return nil }
                    return sources[track.id] == .missing ? track.id : nil
                })
                let local = sources.values.filter { $0 == .local }.count
                let cloud = sources.values.filter { $0 == .cloud }.count
                Self.appendPlaybackLog("phase=source-scan total=\(libraryTracks.count) local=\(local) cloud=\(cloud) missing=\(self.missingSources.count)", error: nil)
                self.requestedArtworkSizes.removeAll()
                self.loadedArtworkSizes.removeAll()
                self.libraryArtworkMisses.removeAll()
                self.catalogArtworkMisses.removeAll()
                self.albumArtwork.removeAll()
                self.artworkMemoryCosts.removeAll()
                self.artworkMemoryBytes = 0
                self.artworkTasks.values.forEach { $0.cancel() }
                self.wallPrefetchTask?.cancel()
                self.wallPrefetchTask = nil
                self.artworkTasks.removeAll()
                self.wallArtworkTaskIDs.removeAll()
                self.artworkRequestTokens.removeAll()
                self.artworkOrder.removeAll()
                self.startPreviewScan()
                self.requestVisibleArtwork()
            } catch {
                guard self.loadToken == token, !Task.isCancelled else { return }
                self.libraryMessage = "无法读取 Apple Music 资料库。请稍后重试。"
                Self.appendPlaybackLog("phase=library-load-failed", error: error)
            }
            self.libraryLoading = false
            self.libraryLoad = nil
        }
    }

    func setOnlyWithCovers(_ enabled: Bool) {
        onlyWithCovers = enabled
        UserDefaults.standard.set(enabled, forKey: "SilverOnlyWithCovers")
        startPreviewScan()
        requestVisibleArtwork()
    }

    private func startPreviewScan() {
        previewScan?.cancel()
        checkingCovers = onlyWithCovers && !allAlbums.isEmpty
        applyVisibility()
        guard checkingCovers else { return }
        let candidates = Self.visibleAlbums(allAlbums, excluding: unavailable.ids.union(missingSources))
        let pending = candidates.filter { previews[$0.id] == nil }
        // Retain a small decoded copy even when the full-size LRU evicts an album.
        let size = max(32, min(112, Int(sqrt(Double(48 * 1024 * 1024 / max(1, candidates.count) / 4)))))
        previewScan = Task { [weak self] in
            guard let self else { return }
            var lastUpdate = Date.distantPast
            // Resolve MusicKit covers independently from the slower local file inventory.
            for localPass in [false, true] {
                let remaining = pending.filter { self.previews[$0.id] == nil }
                for start in stride(from: 0, to: remaining.count, by: 16) {
                    guard !Task.isCancelled else { return }
                    let batch = remaining[start..<min(start + 16, remaining.count)]
                    let resolver = self.localFileResolver
                    await withTaskGroup(of: (String, CGImage?).self) { group in
                        for album in batch {
                            let urls = localPass ? [] : self.libraryArtworkURLs(for: album, width: size, preferred: nil)
                            if !localPass && urls.isEmpty { continue }
                            group.addTask(priority: .utility) {
                                if localPass, let data = await resolver.artworkData(for: album) {
                                    return (album.id, Self.decodedArtwork(from: data, maximumPixelSize: size))
                                }
                                for url in urls {
                                    guard !Task.isCancelled else { break }
                                    if let image = await Self.downloadArtwork(from: url, width: size) {
                                        return (album.id, image)
                                    }
                                }
                                return (album.id, nil)
                            }
                        }
                        for await (id, decoded) in group {
                            guard !Task.isCancelled, let decoded else { continue }
                            self.previews[id] = NSImage(cgImage: decoded, size: .zero)
                            if Date().timeIntervalSince(lastUpdate) > 0.6 {
                                let first = self.albums.isEmpty
                                self.applyVisibility()
                                if first {
                                    Self.appendPlaybackLog("phase=first-cover", error: nil)
                                    self.requestVisibleArtwork()
                                }
                                lastUpdate = Date()
                            }
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                self.applyVisibility()
                Self.appendPlaybackLog("phase=preview-scan local=\(localPass) covers=\(self.previews.count)", error: nil)
            }
            self.checkingCovers = false
            self.applyVisibility()
            self.requestVisibleArtwork()
            Self.appendPlaybackLog("phase=library-filter hidden=\(self.hiddenTrackCount) visible=\(self.playbackQueue.count) albums=\(self.albums.count) withoutCover=\(self.filteredCoverCount)", error: nil)
        }
    }

    private func applyVisibility() {
        let selection = selectedAlbum?.id
        let candidates = Self.visibleAlbums(allAlbums, excluding: unavailable.ids.union(missingSources))
        hiddenTrackCount = allAlbums.reduce(0) { $0 + $1.tracks.count } - candidates.reduce(0) { $0 + $1.tracks.count }
        albums = onlyWithCovers ? candidates.filter { previews[$0.id] != nil } : candidates
        filteredCoverCount = candidates.count - albums.count
        playbackQueue = albums.flatMap(\.tracks)
        libraryMessage = albums.isEmpty && filteredCoverCount > 0 ? "尚未找到带封面的专辑。" : albums.isEmpty ? (hiddenTrackCount > 0
            ? "没有可播放的歌曲。可恢复已隐藏的歌曲后重试。"
            : "Apple Music 资料库中还没有可显示的歌曲。") : nil
        let visible = filteredAlbums
        selectedAlbumIndex = visible.firstIndex { $0.id == selection } ??
            min(selectedAlbumIndex, max(0, visible.count - 1))
        if let id = lyricsShowcaseAlbumID, !visible.contains(where: { $0.id == id }) {
            lyricsShowcaseAlbumID = nil
        }
        let valid = Set(playbackQueue.map(\.id))
        let before = shuffleHistory.prefix(shuffleHistoryIndex).filter { valid.contains($0) }.count
        shuffleHistory.removeAll { !valid.contains($0) }
        shuffleHistoryIndex = min(before, max(0, shuffleHistory.count - 1))
        shuffleRemaining.removeAll { !valid.contains($0) }
    }

    nonisolated static func visibleAlbums(_ source: [LibraryAlbum], excluding ids: Set<String>) -> [LibraryAlbum] {
        guard !ids.isEmpty else { return source }
        return source.compactMap { album in
            let kept = album.tracks.filter { !ids.contains($0.id) }
            guard !kept.isEmpty else { return nil }
            return LibraryAlbum(id: album.id, title: album.title, artist: album.artist,
                                year: album.year, tracks: kept)
        }
    }

    func restoreHiddenTracks() {
        unavailable.restore()
        firstPlaybackFailure.removeAll()
        missingSources.removeAll()
        if onlyWithCovers { setOnlyWithCovers(false) }
        applyVisibility()
        if playbackOrder == .shuffle, let track { resetShuffleHistory(startingAt: track.id) }
        requestVisibleArtwork()
    }

    private func skipUnavailableTrack(_ request: PlaybackRequest, hide: Bool) {
        let id = request.track.id
        let index = playbackQueue.firstIndex { $0.id == id }
        let forward = shuffleHistory.dropFirst(shuffleHistoryIndex + 1).first { $0 != id }
        if hide {
            unavailable.hide(id)
            applyVisibility()
        }
        writePlaybackDiagnostic(request, phase: hide ? "hidden-unavailable" : "skipped-unavailable",
                                queueCount: playbackQueue.count)
        track = nil
        position = 0
        currentArtwork = nil
        beginLoadingLyricsForCurrentTrack()
        playbackMessage = nil
        pendingTransport.removeAll()
        requestVisibleArtwork()
        consecutiveSkips += 1
        guard consecutiveSkips < 3, !playbackQueue.isEmpty else { return }
        let next: LibraryTrack?
        if playbackOrder == .shuffle {
            if let forward, let i = shuffleHistory.firstIndex(of: forward) {
                shuffleHistoryIndex = i
                next = playbackQueue.first { $0.id == forward }
            } else {
                shuffleRemaining.removeAll { $0 == id }
                if shuffleRemaining.isEmpty {
                    shuffleRemaining = playbackQueue.map(\.id).filter { $0 != id }.shuffled()
                }
                guard let nextID = shuffleRemaining.popLast() else { return }
                shuffleHistory.append(nextID)
                shuffleHistoryIndex = shuffleHistory.count - 1
                next = playbackQueue.first { $0.id == nextID }
            }
        } else {
            next = index.map { hide ? $0 : $0 + 1 }.flatMap {
                playbackQueue.indices.contains($0) ? playbackQueue[$0] : nil
            }
        }
        if let next { play(next, preservingPlaybackOrder: true, automaticSkip: true) }
    }

    func setCoverFullscreen(_ isFullscreen: Bool) {
        isCoverFullscreen = isFullscreen
    }

    func setDisplayMode(_ mode: CoverDisplayMode) {
        guard displayMode != mode else { return }
        displayMode = mode
        if mode == .albumWall { lyricsShowcaseAlbumID = nil }
        UserDefaults.standard.set(mode.rawValue, forKey: "CoverCueDisplayMode")
        if mode == .coverFlow {
            cancelWallArtworkRequests()
            trimArtworkCache()
            requestVisibleArtwork()
        }
    }

    func setWindowMinimized(_ minimized: Bool) {
        isWindowMinimized = minimized
        if minimized { beginLoadingLyricsForCurrentTrack() }
    }

    var touchBarDisplayText: String {
        if let displayedLyric, !displayedLyric.isEmpty { return displayedLyric }
        guard let track else { return "尚未播放歌曲" }
        return "\(track.title) · \(track.artist)"
    }

    func activateAlbumFromTouchBar(at index: Int, showingCoverFlow: Bool = true) {
        let list = filteredAlbums
        guard list.indices.contains(index) else { return }
        let album = list[index]
        if showingCoverFlow {
            lyricsShowcaseAlbumID = nil
            setDisplayMode(.coverFlow)
        }
        selectAlbum(at: index, prefetchArtwork: false)
        if !isPlaying(album) { playSelectedAlbum() }
        requestVisibleArtwork()
        noteControlInteraction()
    }

    func showCurrentAlbumLyrics() {
        if let track,
           !filteredAlbums.contains(where: { $0.tracks.contains(where: { $0.id == track.id }) }),
           albums.contains(where: { $0.tracks.contains(where: { $0.id == track.id }) }) {
            searchText = ""
        }
        let list = filteredAlbums
        let currentIndex = track.flatMap { current in
            list.firstIndex(where: { $0.tracks.contains(where: { $0.id == current.id }) })
        }
        guard let index = currentIndex ?? (list.indices.contains(selectedAlbumIndex) ? selectedAlbumIndex : nil) else { return }
        lyricsShowcaseAlbumID = list[index].id
        setDisplayMode(.coverFlow)
        selectAlbum(at: index)
        if track == nil { playSelectedAlbum() }
        else { beginLoadingLyricsForCurrentTrack() }
        noteControlInteraction()
    }

    func closeLyricsShowcase() {
        lyricsShowcaseAlbumID = nil
        noteControlInteraction()
    }

    func toggleCoverFullscreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func updateSearch(_ value: String) {
        searchText = value
        selectedAlbumIndex = 0
        requestVisibleArtwork()
    }

    func selectAlbum(at index: Int, prefetchArtwork: Bool = true) {
        let list = filteredAlbums
        guard !list.isEmpty else {
            selectedAlbumIndex = 0
            return
        }
        let targetIndex = min(max(index, 0), list.count - 1)
        guard targetIndex != selectedAlbumIndex else {
            if prefetchArtwork { requestVisibleArtwork() }
            return
        }
        selectedAlbumIndex = targetIndex
        if prefetchArtwork {
            requestVisibleArtwork()
        }
    }

    func moveAlbum(by offset: Int) {
        selectAlbum(at: selectedAlbumIndex + offset)
    }

    func swipeAlbums(by offset: Int) {
        let previousIndex = selectedAlbumIndex
        selectAlbum(at: previousIndex + offset, prefetchArtwork: false)
        guard selectedAlbumIndex != previousIndex else { return }
        lyricsShowcaseAlbumID = nil
        scheduleCoverSelectionPlayback()
    }

    func playAlbum(at index: Int, animatedCoverTransition: Bool = false) {
        let list = filteredAlbums
        guard list.indices.contains(index) else { return }
        let tappedAlbum = list[index]
        let tappedCurrentCover = index == selectedAlbumIndex
        if tappedCurrentCover, isStartingPlayback { return }
        let isCurrentTrackAlbum = track.map { current in
            tappedAlbum.tracks.contains(where: { $0.id == current.id })
        } ?? false
        selectAlbum(at: index, prefetchArtwork: false)
        if tappedCurrentCover, isCurrentTrackAlbum,
           systemMusicID != nil || usingLocalPlayback || player.queue.currentEntry != nil {
            togglePlayback()
            requestVisibleArtwork()
        } else if animatedCoverTransition, !tappedCurrentCover {
            scheduleCoverSelectionPlayback()
        } else {
            playSelectedAlbum()
            requestVisibleArtwork()
        }
    }

    private func scheduleCoverSelectionPlayback() {
        coverTransitionTask?.cancel()
        isCoverTransitioning = true
        let targetID = selectedAlbum?.id
        coverTransitionTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(85)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.isCoverTransitioning = false
            guard self.selectedAlbum?.id == targetID else { return }
            self.requestVisibleArtwork()
            self.playSelectedAlbum()
            self.coverTransitionTask = nil
        }
    }

    func artwork(for album: LibraryAlbum) -> NSImage? {
        albumArtwork[album.id] ?? previews[album.id]
    }

    func motionArtworkPageURL(for album: LibraryAlbum) -> URL? {
        guard let item = musicTracks[album.artworkTrackID] else { return nil }
        let candidates = [item.albums?.first?.url, item.url].compactMap { $0 }
        for url in candidates {
            guard url.scheme == "https", url.host?.lowercased() == "music.apple.com",
                  url.pathComponents.contains("album"),
                  let albumID = url.pathComponents.last, !albumID.isEmpty,
                  albumID.allSatisfy({ $0.isNumber }) else { continue }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            if let pageURL = components?.url { return pageURL }
        }
        return nil
    }

    func isPlaying(_ album: LibraryAlbum) -> Bool {
        guard isPlaying, let track else { return false }
        return album.tracks.contains(where: { $0.id == track.id })
    }

    func play(_ libraryTrack: LibraryTrack, preservingPlaybackOrder: Bool = false,
              automaticSkip: Bool = false) {
        guard !isShuttingDown, playbackQueue.contains(where: { $0.id == libraryTrack.id }) else { return }
        if !automaticSkip { consecutiveSkips = 0 }
        coverTransitionTask?.cancel()
        coverTransitionTask = nil
        isCoverTransitioning = false
        let musicTrack = musicTracks[libraryTrack.id]
        guard musicTrack != nil || libraryTrack.localURL != nil else {
            playbackMessage = "这首歌曲已不在当前资料库中，请重新读取资料库后再试。"
            return
        }
        playbackGeneration += 1
        if let nativePlayTask {
            nativePlayTask.cancel()
            player.stop()
        }
        catalogLookupTask?.cancel()
        systemStartTask?.cancel()
        // Native prepare/play calls must finish before another queue replaces them.
        // Swipes replace only this pending request; the worker itself stays alive.
        pendingPlayRequest = PlaybackRequest(generation: playbackGeneration, track: libraryTrack,
                                             musicTrack: musicTrack)
        pendingTransport.removeAll()
        playbackMessage = nil
        isStartingPlayback = true
        status = .paused
        track = TrackInfo(id: libraryTrack.id, title: libraryTrack.title, artist: libraryTrack.artist,
                          album: libraryTrack.album, duration: libraryTrack.duration)
        position = 0
        beginLoadingLyricsForCurrentTrack()
        loadCurrentArtwork(from: musicTrack?.artwork)
        if playbackOrder == .shuffle, !preservingPlaybackOrder {
            resetShuffleHistory(startingAt: libraryTrack.id)
        }
        if let index = filteredAlbums.firstIndex(where: { $0.tracks.contains(where: { $0.id == libraryTrack.id }) }) {
            selectAlbum(at: index)
            if lyricsShowcaseAlbumID != nil { lyricsShowcaseAlbumID = selectedAlbum?.id }
        }
        startPlaybackWorkerIfNeeded()
    }

    func playSelectedAlbum() {
        guard let firstTrack = selectedAlbum?.tracks.first else { return }
        play(firstTrack)
    }

    func retryPlayback() {
        if let current = track, let failedTrack = playbackQueue.first(where: { $0.id == current.id }) {
            play(failedTrack, preservingPlaybackOrder: true)
        } else {
            playSelectedAlbum()
        }
    }

    func openOfficialRecording() {
        guard let current = track, let libraryTrack = playbackQueue.first(where: { $0.id == current.id }) else { return }
        let sourceURL = musicTracks[current.id]?.url
        let storefront = Locale.current.region?.identifier.lowercased() ?? "us"
        Task {
            let page: URL?
            if CatalogSongLookup.catalogID(from: sourceURL) != nil {
                page = sourceURL
            } else {
                page = await CatalogSongLookup.publicSongURL(for: libraryTrack, storefront: storefront)
            }
            if let page, var nativeURL = URLComponents(url: page, resolvingAgainstBaseURL: false) {
                nativeURL.scheme = "music"
                if let url = nativeURL.url, NSWorkspace.shared.open(url) { return }
                NSWorkspace.shared.open(page)
                return
            }

            var search = URLComponents()
            search.scheme = "https"
            search.host = "music.apple.com"
            search.path = "/\(storefront)/search"
            search.queryItems = [URLQueryItem(name: "term", value: "\(libraryTrack.title) \(libraryTrack.artist)")]
            if let url = search.url { NSWorkspace.shared.open(url) }
        }
    }

    func togglePlayback() {
        guard !isStartingPlayback else { return }
        if systemMusicID != nil {
            if status == .stopped { retryPlayback() }
            else { enqueueTransport(.toggle) }
        } else if !usingLocalPlayback, player.queue.currentEntry == nil {
            playSelectedAlbum()
        } else {
            enqueueTransport(.toggle)
        }
    }

    func nextTrack() {
        lyricsShowcaseAlbumID = nil
        guard track != nil else { playSelectedAlbum(); return }
        advanceTrack(by: 1)
    }

    func previousTrack() {
        guard track != nil else { playSelectedAlbum(); return }
        let currentTime = systemMusicID != nil ? position :
            (usingLocalPlayback ? localPlayer.currentTime().seconds : player.playbackTime)
        if !isStartingPlayback, currentTime.isFinite, currentTime > 3 { seek(to: 0) }
        else {
            lyricsShowcaseAlbumID = nil
            advanceTrack(by: -1)
        }
    }

    func skipToPreviousTrack() {
        lyricsShowcaseAlbumID = nil
        guard track != nil else { playSelectedAlbum(); return }
        advanceTrack(by: -1)
    }

    private func beginLoadingLyricsForCurrentTrack() {
        lyricTask?.cancel()
        lyricCues = []
        displayedLyric = nil
        lyricLines = []
        currentLyricIndex = nil
        lyricsAreTimed = false
        guard let current = track,
              (isWindowMinimized || lyricsShowcaseAlbumID != nil),
              let libraryTrack = playbackQueue.first(where: { $0.id == current.id }) ??
                albums.lazy.flatMap(\.tracks).first(where: { $0.id == current.id }) else { return }
        lyricTask = Task { [weak self] in
            guard let self,
                  let fileURL = try? await self.localFileResolver.fileURL(for: libraryTrack),
                  !Task.isCancelled else { return }
            let cues = await LocalLyricProvider.cues(for: fileURL)
            guard !Task.isCancelled, self.track?.id == current.id else { return }
            self.lyricCues = cues
            self.lyricLines = cues.map(\.text)
            self.lyricsAreTimed = cues.first?.time != nil
            self.updateDisplayedLyric()
        }
    }

    private func updateDisplayedLyric() {
        guard !lyricCues.isEmpty else {
            if displayedLyric != nil { displayedLyric = nil }
            if currentLyricIndex != nil { currentLyricIndex = nil }
            return
        }
        let text: String
        if lyricCues[0].time != nil {
            let index = lyricCues.lastIndex(where: { ($0.time ?? 0) <= position + 0.12 })
            if currentLyricIndex != index { currentLyricIndex = index }
            text = index.map { lyricCues[$0].text } ?? ""
        } else {
            if currentLyricIndex != nil { currentLyricIndex = nil }
            text = lyricCues[0].text
        }
        if displayedLyric != text { displayedLyric = text }
    }

    private func resetShuffleHistory(startingAt id: String) {
        shuffleHistory = [id]
        shuffleHistoryIndex = 0
        shuffleRemaining = playbackQueue.map(\.id).filter { $0 != id }.shuffled()
    }

    private func advanceTrack(by direction: Int) {
        guard let currentID = track?.id else { return }
        let target: LibraryTrack?
        if playbackOrder == .shuffle {
            if shuffleHistory.isEmpty { resetShuffleHistory(startingAt: currentID) }
            if direction < 0 {
                guard shuffleHistoryIndex > 0 else { return }
                shuffleHistoryIndex -= 1
            } else if shuffleHistoryIndex + 1 < shuffleHistory.count {
                shuffleHistoryIndex += 1
            } else {
                if shuffleRemaining.isEmpty {
                    shuffleRemaining = playbackQueue.map(\.id).filter { $0 != currentID }.shuffled()
                }
                guard let nextID = shuffleRemaining.popLast() else { return }
                shuffleHistory.append(nextID)
                shuffleHistoryIndex = shuffleHistory.count - 1
            }
            let targetID = shuffleHistory[shuffleHistoryIndex]
            target = playbackQueue.first(where: { $0.id == targetID })
        } else if let index = playbackQueue.firstIndex(where: { $0.id == currentID }),
                  playbackQueue.indices.contains(index + direction) {
            target = playbackQueue[index + direction]
        } else {
            target = nil
        }
        if let target { play(target, preservingPlaybackOrder: true) }
    }

    private func handleNaturalCompletion() {
        guard let currentID = track?.id else { return }
        if playbackOrder == .repeatOne {
            if let current = playbackQueue.first(where: { $0.id == currentID }) {
                play(current, preservingPlaybackOrder: true)
            }
        } else {
            advanceTrack(by: 1)
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, !isStartingPlayback else { return }
        let safePosition = max(0, min(seconds, track?.duration ?? seconds))
        position = safePosition
        enqueueTransport(.seek(safePosition))
    }

    func clearPlaybackMessage() {
        playbackMessage = nil
    }

    private func enqueueTransport(_ command: TransportCommand) {
        guard !isShuttingDown else { return }
        pendingTransport.append(TransportRequest(generation: playbackGeneration, command: command))
        startPlaybackWorkerIfNeeded()
    }

    private func startPlaybackWorkerIfNeeded() {
        guard playbackTask == nil, !isShuttingDown else { return }
        playbackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPlaybackWorker()
            self.playbackTask = nil
        }
    }

    private func runPlaybackWorker() async {
        while !Task.isCancelled, !isShuttingDown {
            if let request = pendingPlayRequest {
                pendingPlayRequest = nil
                await prepareAndPlay(request)
            } else if !pendingTransport.isEmpty {
                let request = pendingTransport.removeFirst()
                guard request.generation == playbackGeneration else { continue }
                await performTransport(request)
            } else {
                return
            }
        }
    }

    private func isCurrent(_ request: PlaybackRequest) -> Bool {
        request.generation == playbackGeneration && !Task.isCancelled && !isShuttingDown
    }

    private func prepareAndPlay(_ request: PlaybackRequest) async {
        guard isCurrent(request) else { return }
        stopLocalPlayback()
        catalogPlaybackID = nil
        lastNativeStatus = .stopped
        lastNativePlaybackTime = 0
        userPausedNative = false
        player.stop()
        player.state.repeatMode = MusicKit.MusicPlayer.RepeatMode.none
        player.state.shuffleMode = .off
        systemMusicRefreshTask?.cancel()
        if let id = systemMusicID {
            systemMusicID = nil
            try? await SystemMusicPlayback.stop(id)
            guard isCurrent(request) else { return }
        }
        let prefersSystemMusic = SilverPreferences.shared.prefersSystemMusic
        var systemStart: SystemMusicStart = .unavailable
        if prefersSystemMusic {
            systemStart = await startSystemMusic(request)
            guard isCurrent(request) else { return }
            if systemStart == .started {
                firstPlaybackFailure.removeValue(forKey: request.track.id)
                isStartingPlayback = false
                refresh()
                return
            }
        }

        do {
            if request.track.localURL != nil {
                let started = await startLocalFallback(request)
                guard isCurrent(request) else { return }
                if started {
                    firstPlaybackFailure.removeValue(forKey: request.track.id)
                    isStartingPlayback = false
                    refresh()
                    return
                }
            }
            guard let native = request.musicTrack else {
                isStartingPlayback = false
                status = .stopped
                if SilverPreferences.shared.quickSkip { skipUnavailableTrack(request, hide: false) }
                else { playbackMessage = "本地歌曲无法播放，请检查文件是否仍可读取。" }
                return
            }
            try await playNative(native, for: request, source: "single")
            guard isCurrent(request) else { return }
        } catch {
            guard isCurrent(request) else { return }
            player.stop()
            player.queue = ApplicationMusicPlayer.Queue(for: [Track]())
            let localStarted = request.track.localURL == nil ? await startLocalFallback(request) : false
            guard isCurrent(request) else { return }
            if !localStarted {
                let quickSkip = SilverPreferences.shared.quickSkip && !prefersSystemMusic
                if !prefersSystemMusic && !quickSkip {
                    systemStart = await startSystemMusic(request)
                    guard isCurrent(request) else { return }
                }
                let nsError = error as NSError
                let failedToPrepare = nsError.domain == "MPMusicPlayerControllerErrorDomain" && nsError.code == 6
                let catalogStarted = !quickSkip && systemStart != .started && failedToPrepare ? await startCatalogFallback(request) : false
                guard isCurrent(request) else { return }
                if systemStart != .started, !catalogStarted {
                    isStartingPlayback = false
                    status = .stopped
                    if failedToPrepare, systemStart == .unavailable,
                       network.currentPath.status == .satisfied,
                       MusicAuthorization.currentStatus == .authorized {
                        let now = Date()
                        let first = firstPlaybackFailure[request.track.id]
                        let repeated = first.map { (300...86_400).contains(now.timeIntervalSince($0)) } ?? false
                        if first == nil || (first.map { now.timeIntervalSince($0) > 86_400 } ?? false) {
                            firstPlaybackFailure[request.track.id] = now
                        }
                        skipUnavailableTrack(request, hide: repeated)
                    } else if error is PlaybackTimeout {
                        playbackMessage = "Apple Music 播放连接超时。可以重试或切换歌曲。"
                    } else if failedToPrepare && quickSkip {
                        playbackMessage = "暂时无法连接 Apple Music。连接恢复后可以重试。"
                    } else if systemStart == .permissionDenied {
                        playbackMessage = SystemMusicPlayback.Failure.automationDenied.localizedDescription
                    } else if playbackMessage == nil {
                        playbackMessage = failedToPrepare
                            ? "《\(request.track.title)》暂时无法播放。"
                            : "《\(request.track.title)》暂时无法播放。\n\n" + Self.playbackErrorMessage(error)
                    }
                    return
                }
            }
        }
        firstPlaybackFailure.removeValue(forKey: request.track.id)
        isStartingPlayback = false
        playbackMessage = nil
        refresh()
    }

    private func startSystemMusic(_ request: PlaybackRequest) async -> SystemMusicStart {
        do {
            writePlaybackDiagnostic(request, phase: "system-music-lookup", queueCount: 0)
            let task = Task { try await SystemMusicPlayback.start(request.track) }
            systemStartTask = task
            defer { systemStartTask = nil }
            guard let id = try await task.value else {
                writePlaybackDiagnostic(request, phase: "system-music-unavailable", queueCount: 0)
                return .unavailable
            }
            guard isCurrent(request) else {
                try? await SystemMusicPlayback.stop(id)
                return .unavailable
            }
            systemMusicID = id
            lastSystemMusicPosition = 0
            status = .playing
            writePlaybackDiagnostic(request, phase: "system-music-playing", queueCount: 1)
            return .started
        } catch let error as SystemMusicPlayback.Failure {
            writePlaybackDiagnostic(request, phase: "system-music-failed", queueCount: 0, error: error)
            if case .automationDenied = error { return .permissionDenied }
            return .failed
        } catch {
            writePlaybackDiagnostic(request, phase: "system-music-failed", queueCount: 0, error: error)
            return .failed
        }
    }

    private func refreshSystemMusic(_ id: String) {
        guard systemMusicRefreshTask == nil else { return }
        let generation = playbackGeneration
        systemMusicRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.systemMusicRefreshTask = nil }
            let snapshot = try? await SystemMusicPlayback.snapshot(id)
            guard !Task.isCancelled, !self.isShuttingDown, !self.isStartingPlayback,
                  self.playbackGeneration == generation, self.systemMusicID == id else { return }
            guard let snapshot else { return }
            switch snapshot.state {
            case .playing, .paused:
                self.status = snapshot.state == .playing ? .playing : .paused
                self.lastSystemMusicPosition = snapshot.position
                if !self.isSeeking { self.position = snapshot.position }
                self.updateDisplayedLyric()
            case .stopped, .other:
                let duration = self.track?.duration ?? 0
                let finished = snapshot.state == .stopped && self.status == .playing && duration > 0 &&
                    self.lastSystemMusicPosition >= max(0, duration - 3.5)
                self.status = .stopped
                if snapshot.state == .other { self.systemMusicID = nil }
                if finished, self.completedGeneration != generation {
                    self.completedGeneration = generation
                    self.handleNaturalCompletion()
                }
            }
        }
    }

    private func playNative(_ item: Track, for request: PlaybackRequest, source: String) async throws {
        player.queue = ApplicationMusicPlayer.Queue(for: [item], startingAt: item)
        // play() prepares a fresh queue as needed. Avoid a second preparation on failure.
        let phase = "play-\(source)"
        writePlaybackDiagnostic(request, phase: phase, queueCount: 1)
        let operation = Task { try await player.play() }
        nativePlayTask = operation
        var timedOut = false
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(9)) } catch { return }
            guard isCurrent(request) else { return }
            timedOut = true
            operation.cancel()
            player.stop()
            isStartingPlayback = false
            status = .stopped
            playbackMessage = "Apple Music 播放连接超时。可以重试或切换歌曲。"
        }
        defer {
            watchdog.cancel()
            nativePlayTask = nil
        }
        do {
            try await operation.value
            if timedOut { throw PlaybackTimeout() }
        } catch {
            let failure = timedOut ? PlaybackTimeout() : error
            writePlaybackDiagnostic(request, phase: phase + "-failed", queueCount: 1, error: failure)
            throw failure
        }
        guard isCurrent(request) else { return }
        writePlaybackDiagnostic(request, phase: source == "catalog" ? "catalog-playing" : "playing", queueCount: 1)
    }

    private func startCatalogFallback(_ request: PlaybackRequest) async -> Bool {
        guard case .song(let source)? = request.musicTrack else { return false }
        do {
            writePlaybackDiagnostic(request, phase: "catalog-lookup", queueCount: 0)
            let lookup = Task { try await CatalogSongLookup.song(for: source) }
            catalogLookupTask = lookup
            defer { catalogLookupTask = nil }
            let match = try await lookup.value
            guard isCurrent(request) else { return false }
            guard let match else {
                writePlaybackDiagnostic(request, phase: "catalog-match-unavailable", queueCount: 0)
                return false
            }
            try await playNative(.song(match), for: request, source: "catalog")
            guard isCurrent(request) else { return false }
            // Keep the selected library item as the identity for lyrics and the playback order.
            catalogPlaybackID = match.id
            if source.artwork == nil { loadCurrentArtwork(from: match.artwork) }
            return true
        } catch {
            guard isCurrent(request) else { return false }
            player.stop()
            player.queue = ApplicationMusicPlayer.Queue(for: [Track]())
            writePlaybackDiagnostic(request, phase: "catalog-fallback-failed", queueCount: 0, error: error)
            return false
        }
    }

    private func performTransport(_ request: TransportRequest) async {
        guard request.generation == playbackGeneration, !isShuttingDown else { return }
        var phase = "transport"
        do {
            switch request.command {
            case .toggle:
                if let id = systemMusicID {
                    phase = "system-music-toggle"
                    try await SystemMusicPlayback.toggle(id)
                } else if usingLocalPlayback {
                    if localPlayer.timeControlStatus != .paused, !localPlaybackEnded {
                        phase = "local-pause"
                        localPlayer.pause()
                    } else {
                        phase = "local-resume"
                        if localPlaybackEnded { await seekLocal(to: 0) }
                        guard request.generation == playbackGeneration, !Task.isCancelled, !isShuttingDown else { return }
                        localPlaybackEnded = false
                        localPlayer.play()
                    }
                } else if player.state.playbackStatus == .playing {
                    phase = "pause"
                    userPausedNative = true
                    player.pause()
                } else {
                    phase = "resume"
                    userPausedNative = false
                    try await player.play()
                }
            case .seek(let seconds):
                phase = "seek"
                if let id = systemMusicID {
                    phase = "system-music-seek"
                    try await SystemMusicPlayback.seek(id, to: seconds)
                    lastSystemMusicPosition = seconds
                } else if usingLocalPlayback { await seekLocal(to: seconds) }
                else {
                    player.playbackTime = seconds
                    lastNativePlaybackTime = seconds
                }
            }
            guard request.generation == playbackGeneration, !Task.isCancelled, !isShuttingDown else { return }
            refresh()
        } catch {
            guard request.generation == playbackGeneration, !Task.isCancelled, !isShuttingDown else { return }
            writeTransportDiagnostic(phase: phase, error: error)
            playbackMessage = (error as? SystemMusicPlayback.Failure)?.localizedDescription ?? Self.playbackErrorMessage(error)
        }
    }

    private func libraryID(for song: Song) -> String {
        let rawID = song.id.rawValue
        return musicTracks[rawID] != nil ? rawID : playbackQueue.first(where: {
            $0.title == song.title && $0.artist == song.artistName && $0.album == (song.albumTitle ?? "")
        })?.id ?? rawID
    }

    private func startLocalFallback(_ request: PlaybackRequest) async -> Bool {
        do {
            writePlaybackDiagnostic(request, phase: "local-file-resolve", queueCount: 1)
            guard let url = try await localFileResolver.fileURL(for: request.track) else {
                writePlaybackDiagnostic(request, phase: "local-file-unavailable", queueCount: 1)
                return false
            }
            guard isCurrent(request) else { return false }
            let asset = AVURLAsset(url: url)
            let playable = try await asset.load(.isPlayable)
            let protected = try await asset.load(.hasProtectedContent)
            guard isCurrent(request) else { return false }
            guard playable, !protected else {
                let error = NSError(domain: "CoverCue.LocalPlayback", code: 2001, userInfo: [
                    NSLocalizedDescriptionKey: protected ? "Local audio is protected" : "Local audio is not playable"
                ])
                writePlaybackDiagnostic(request, phase: "local-file-rejected", queueCount: 1, error: error)
                return false
            }

            player.stop()
            stopLocalPlayback()
            let item = AVPlayerItem(asset: asset)
            localPlayer.replaceCurrentItem(with: item)
            usingLocalPlayback = true
            localPlaybackEnded = false
            reportedLocalFailure = false
            let generation = request.generation
            let expectedID = request.track.id
            localEndObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isShuttingDown, self.usingLocalPlayback,
                          self.playbackGeneration == generation, self.track?.id == expectedID else { return }
                    self.localPlaybackEnded = true
                    self.status = .stopped
                    guard self.completedGeneration != generation else { return }
                    self.completedGeneration = generation
                    self.handleNaturalCompletion()
                }
            }
            localPlayer.play()
            writePlaybackDiagnostic(request, phase: "local-playing", queueCount: 1)
            return true
        } catch {
            // Missing iTunesLibrary access or an unusable file must not replace the MusicKit error.
            writePlaybackDiagnostic(request, phase: "local-fallback-failed", queueCount: 1, error: error)
            return false
        }
    }

    private func stopLocalPlayback() {
        if let localEndObserver {
            NotificationCenter.default.removeObserver(localEndObserver)
            self.localEndObserver = nil
        }
        localPlayer.pause()
        localPlayer.replaceCurrentItem(with: nil)
        usingLocalPlayback = false
        localPlaybackEnded = false
        reportedLocalFailure = false
    }

    private func seekLocal(to seconds: Double) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            localPlayer.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                             toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                continuation.resume()
            }
        }
        localPlaybackEnded = false
    }

    private func writePlaybackDiagnostic(_ request: PlaybackRequest, phase: String,
                                         queueCount: Int, error: Error? = nil) {
        let elapsed = (DispatchTime.now().uptimeNanoseconds - request.started) / 1_000_000
        let summary = "phase=\(phase) generation=\(request.generation) id=\(request.track.id) " +
            "song=\(request.track.title) album=\(request.track.album) " +
            "hasPlayParameters=\(request.musicTrack?.playParameters != nil) queueCount=\(queueCount) elapsedMs=\(elapsed)"
        Self.appendPlaybackLog(summary, error: error)
    }

    private func writeTransportDiagnostic(phase: String, error: Error) {
        Self.appendPlaybackLog("phase=\(phase) generation=\(playbackGeneration) " +
            "id=\(track?.id ?? "none") backend=\(usingLocalPlayback ? "local" : "native")", error: error)
    }

    private static let logQueue = DispatchQueue(label: "Silver.playback-log", qos: .utility)

    private static func appendPlaybackLog(_ summary: String, error: Error?) {
        let time = Date()
        logQueue.async { persistDiagnostic(summary, time: time, error: error) }
    }

    private nonisolated static func persistDiagnostic(_ summary: String, time: Date, error: Error?) {
        let fileManager = FileManager.default
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let directory = support.appendingPathComponent("Silver", isDirectory: true)
        let url = directory.appendingPathComponent("playback.log")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var message = "\(ISO8601DateFormatter().string(from: time)) \(summary)\n"
            if let error {
                let nsError = error as NSError
                let diagnostic: [String: Any] = [
                    "domain": nsError.domain, "code": nsError.code,
                    "userInfo": sanitizedDiagnosticValue(nsError.userInfo)
                ]
                message += "\(diagnostic)\n"
            }
            var contents = (try? Data(contentsOf: url)) ?? Data()
            if contents.count > 128 * 1024 {
                let recent = contents.suffix(64 * 1024)
                if let newline = recent.firstIndex(of: 10) {
                    contents = Data(recent.suffix(from: recent.index(after: newline)))
                } else {
                    contents.removeAll()
                }
            }
            // Error dictionaries are small in normal use; cap unusually large diagnostics.
            contents.append(Data(message.utf8.prefix(64 * 1024)))
            try contents.write(to: url, options: .atomic)
        } catch {
            // Diagnostic storage never prevents music playback.
        }
    }

    private nonisolated static func sanitizedDiagnosticValue(_ value: Any, depth: Int = 0) -> Any {
        guard depth < 8 else { return "<nested diagnostic>" }
        if let error = value as? NSError {
            return ["domain": error.domain, "code": error.code,
                    "userInfo": sanitizedDiagnosticValue(error.userInfo, depth: depth + 1)] as [String: Any]
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues { nested in sanitizedDiagnosticValue(nested, depth: depth + 1) }
                .reduce(into: [String: Any]()) { result, element in
                    let key = element.key.lowercased().replacingOccurrences(of: "_", with: "")
                    result[element.key] = key.contains("token") || key.contains("authorization") ||
                        key.contains("credential") || key.contains("playparameters") ? "<redacted>" : element.value
                }
        }
        if let array = value as? [Any] {
            return array.map { sanitizedDiagnosticValue($0, depth: depth + 1) }
        }
        if let data = value as? Data { return "<\(data.count) bytes>" }
        let string = String(describing: value)
        return string
            .replacingOccurrences(of: "(?i)(bearer\\s+)[A-Za-z0-9._~+/-]+", with: "$1<redacted>", options: .regularExpression)
            .replacingOccurrences(of: "eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+", with: "<redacted>", options: .regularExpression)
            .replacingOccurrences(of: "(?i)([?&](?:access_token|token|authorization)=)[^&\\s]+", with: "$1<redacted>", options: .regularExpression)
    }

    private static func errorDetails(_ error: Error) -> String {
        var details: [String] = []
        var current: NSError? = error as NSError
        var seen = Set<ObjectIdentifier>()
        while let nsError = current, seen.insert(ObjectIdentifier(nsError)).inserted {
            details.append("\(nsError.domain)（\(nsError.code)）：\(nsError.localizedDescription)")
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return details.joined(separator: "\n")
    }

    private static func playbackErrorMessage(_ error: Error) -> String {
        let details = errorDetails(error)
        let tokenError = error as? MusicTokenRequestError
        switch tokenError {
        case .developerTokenRequestFailed:
            return "Silver 尚未获得 Apple Music 开发者服务授权。需要为这个 App 配置 Apple Developer 账号和 MusicKit 服务后，才能在 App 内独立播放。\n\n\(details)"
        case .permissionDenied:
            return "请在“系统设置 → 隐私与安全性 → 媒体与 Apple Music”中允许 Silver。\n\n\(details)"
        case .userNotSignedIn, .userTokenRevoked, .userTokenRequestFailed:
            return "无法验证 Apple Music 账号。请检查 Apple Music 登录状态和订阅。\n\n\(details)"
        default:
            return "内置播放器未能开始播放。\n\n\(details)"
        }
    }

    private func requestVisibleArtwork() {
        let visible = filteredAlbums
        guard !visible.isEmpty else { return }
        let selected = min(max(selectedAlbumIndex, 0), visible.count - 1)
        let lower = max(0, selected - 2)
        let upper = min(visible.count - 1, selected + 2)
        let needed = Set(visible[lower...upper].map(\.id))
        let stale = artworkTasks.keys.filter {
            (requestedArtworkSizes[$0] ?? 0) >= 320 && !needed.contains($0) && !wallArtworkTaskIDs.contains($0)
        }
        stale.forEach(cancelArtworkRequest)
        requestArtwork([visible[selected]], width: 960)
        let near = visible[max(0, selected - 1)...min(visible.count - 1, selected + 1)]
            .filter { $0.id != visible[selected].id }
        requestArtwork(near, width: 640)
        let nearIDs = Set(near.map(\.id))
        let far = visible[lower...upper].filter {
            $0.id != visible[selected].id && !nearIDs.contains($0.id)
        }
        requestArtwork(far, width: 320)
    }

    func requestWallArtwork(for albums: [LibraryAlbum], targetPixelWidth: Int) {
        wallPrefetchTask?.cancel()
        let needed = Set(albums.map(\.id))
        let stale = wallArtworkTaskIDs.filter { !needed.contains($0) }
        stale.forEach(cancelArtworkRequest)
        let width = min(420, max(128, targetPixelWidth))
        wallPrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Fill the wall from the library before the rate-limited catalog lookups.
            for allowCatalog in [false, true] {
                for start in stride(from: 0, to: albums.count, by: 4) {
                    guard !Task.isCancelled else { return }
                    let batch = Array(albums[start..<min(start + 4, albums.count)])
                    self.requestArtwork(batch, width: width, allowCatalog: allowCatalog)
                    for album in batch where self.requestedArtworkSizes[album.id] == width {
                        self.wallArtworkTaskIDs.insert(album.id)
                    }
                    let tasks = batch.compactMap { self.artworkTasks[$0.id] }
                    for task in tasks { await task.value }
                }
            }
        }
    }

    func cancelWallArtworkRequests() {
        wallPrefetchTask?.cancel()
        wallPrefetchTask = nil
        for id in Array(wallArtworkTaskIDs) { cancelArtworkRequest(for: id) }
    }

    func requestTouchBarArtwork(for albums: [LibraryAlbum]) {
        requestArtwork(albums, width: 128)
    }

    private func cancelArtworkRequest(for id: String) {
        artworkTasks.removeValue(forKey: id)?.cancel()
        wallArtworkTaskIDs.remove(id)
        artworkRequestTokens.removeValue(forKey: id)
        requestedArtworkSizes.removeValue(forKey: id)
    }

    private func requestArtwork(_ albums: [LibraryAlbum], width: Int, allowCatalog: Bool = true,
                                preferredArtwork: Artwork? = nil) {
        for album in albums {
            if (loadedArtworkSizes[album.id] ?? 0) >= width {
                artworkOrder.removeAll { $0 == album.id }
                artworkOrder.append(album.id)
                continue
            }
            guard (requestedArtworkSizes[album.id] ?? 0) < width else { continue }
            let now = Date()
            let tryLibrary = preferredArtwork != nil || now >= (libraryArtworkMisses[album.id] ?? .distantPast)
            let tryCatalog = allowCatalog && now >= (catalogArtworkMisses[album.id] ?? .distantPast)
            guard tryLibrary || tryCatalog else { continue }
            let urls = tryLibrary ? libraryArtworkURLs(for: album, width: width, preferred: preferredArtwork) : []
            artworkTasks[album.id]?.cancel()
            wallArtworkTaskIDs.remove(album.id)
            requestedArtworkSizes[album.id] = width
            let token = UUID()
            artworkRequestTokens[album.id] = token
            artworkTasks[album.id] = Task { [weak self] in
                defer {
                    if let self, self.artworkRequestTokens[album.id] == token {
                        self.artworkTasks.removeValue(forKey: album.id)
                        self.wallArtworkTaskIDs.remove(album.id)
                        self.artworkRequestTokens.removeValue(forKey: album.id)
                        self.requestedArtworkSizes.removeValue(forKey: album.id)
                    }
                }
                guard let self else { return }
                var decoded: CGImage?
                if tryLibrary {
                    for url in urls {
                        guard !Task.isCancelled else { return }
                        decoded = await Self.downloadArtwork(from: url, width: width)
                        if decoded != nil { break }
                    }
                    if decoded == nil, !Task.isCancelled,
                       let data = await self.localFileResolver.artworkData(for: album) {
                        decoded = await Task.detached(priority: .utility) {
                            Self.decodedArtwork(from: data, maximumPixelSize: width)
                        }.value
                    }
                    guard !Task.isCancelled, self.artworkRequestTokens[album.id] == token else { return }
                    if decoded == nil { self.libraryArtworkMisses[album.id] = Date().addingTimeInterval(120) }
                }
                if decoded == nil, tryCatalog {
                    if let url = await AlbumPageLookup.shared.artworkURL(title: album.title, artist: album.artist),
                       !Task.isCancelled {
                        decoded = await Self.downloadArtwork(from: url, width: width)
                    }
                    guard !Task.isCancelled, self.artworkRequestTokens[album.id] == token else { return }
                    if decoded == nil { self.catalogArtworkMisses[album.id] = Date().addingTimeInterval(300) }
                }
                guard !Task.isCancelled,
                      self.artworkRequestTokens[album.id] == token,
                      let cgImage = decoded else { return }
                let image = NSImage(cgImage: cgImage,
                                    size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
                let cost = cgImage.bytesPerRow * cgImage.height
                self.artworkMemoryBytes += cost - (self.artworkMemoryCosts[album.id] ?? 0)
                self.artworkMemoryCosts[album.id] = cost
                self.albumArtwork[album.id] = image
                self.loadedArtworkSizes[album.id] = width
                if self.track.map({ current in album.tracks.contains(where: { $0.id == current.id }) }) ?? false {
                    self.currentArtwork = image
                }
                self.artworkOrder.removeAll { $0 == album.id }
                self.artworkOrder.append(album.id)
                self.trimArtworkCache()
            }
        }
    }

    private func libraryArtworkURLs(for album: LibraryAlbum, width: Int, preferred: Artwork?) -> [URL] {
        var urls: [URL] = []
        if let url = preferred?.url(width: width, height: width) { urls.append(url) }
        for track in album.tracks {
            guard let item = musicTracks[track.id] else { continue }
            for artwork in [item.artwork, item.albums?.first?.artwork] {
                if let url = artwork?.url(width: width, height: width), !urls.contains(url) {
                    urls.append(url)
                    if urls.count == 3 { return urls }
                }
            }
        }
        return urls
    }

    private nonisolated static func downloadArtwork(from url: URL, width: Int) async -> CGImage? {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 6)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) != false,
              !Task.isCancelled else { return nil }
        return await Task.detached(priority: .utility) {
            Self.decodedArtwork(from: data, maximumPixelSize: width)
        }.value
    }

    private func trimArtworkCache() {
        let limit = (displayMode == .albumWall ? 64 : 32) * 1024 * 1024
        let selectedID = selectedAlbum?.id
        while artworkMemoryBytes > limit,
              let index = artworkOrder.firstIndex(where: { $0 != selectedID }) {
            let oldID = artworkOrder.remove(at: index)
            artworkMemoryBytes -= artworkMemoryCosts.removeValue(forKey: oldID) ?? 0
            albumArtwork.removeValue(forKey: oldID)
            loadedArtworkSizes.removeValue(forKey: oldID)
        }
    }

    private nonisolated static func decodedArtwork(from data: Data, maximumPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func loadCurrentArtwork(from artwork: Artwork?) {
        guard let currentID = track?.id,
              let album = albums.first(where: { $0.tracks.contains(where: { $0.id == currentID }) }) else {
            currentArtwork = nil
            return
        }
        currentArtwork = self.artwork(for: album)
        requestArtwork([album], width: 960, preferredArtwork: artwork)
    }

    private static func groupAlbums(from tracks: [LibraryTrack]) -> [LibraryAlbum] {
        let grouped = Dictionary(grouping: tracks) { track -> String in
            let title = track.album.isEmpty ? track.title : track.album
            let artist: String
            if !track.albumArtist.isEmpty {
                artist = track.albumArtist
            } else if track.isCompilation {
                artist = "群星"
            } else {
                artist = track.artist
            }
            return "\(title)\u{1F}\(artist)"
        }

        return grouped.map { key, group in
            let orderedTracks = group.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let first = orderedTracks[0]
            let title = first.album.isEmpty ? first.title : first.album
            let artist: String
            if !first.albumArtist.isEmpty {
                artist = first.albumArtist
            } else if first.isCompilation {
                artist = "群星"
            } else {
                artist = first.artist
            }
            return LibraryAlbum(
                id: key,
                title: title,
                artist: artist,
                year: orderedTracks.map(\.year).first(where: { $0 > 0 }) ?? 0,
                tracks: orderedTracks
            )
        }
        .sorted {
            let albumOrder = $0.title.localizedStandardCompare($1.title)
            if albumOrder != .orderedSame { return albumOrder == .orderedAscending }
            return $0.artist.localizedStandardCompare($1.artist) == .orderedAscending
        }
    }
}

