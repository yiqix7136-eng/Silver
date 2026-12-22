import Foundation
import iTunesLibrary

/// Resolves only an exact, unprotected local copy from the system music library.
/// The native MusicKit player remains responsible for cloud and protected items.
actor LocalMusicFileResolver {
    private var library: ITLibrary?
    private var mediaItemsByMetadata: [Metadata: [LocalItem]]?
    private var mediaItemsBySong: [SongKey: [LocalItem]] = [:]
    private var artworkItemsByAlbum: [String: [ITLibMediaItem]] = [:]
    private var sources: [Metadata: Set<Source>] = [:]
    enum Source { case local, cloud, missing, unknown }

    func inventory(_ tracks: [LibraryTrack]) throws -> [String: Source] {
        library = nil
        mediaItemsByMetadata = nil
        try loadLibraryIfNeeded()
        var result: [String: Source] = [:]
        for track in tracks {
            try Task.checkCancellation()
            let key = Metadata(title: track.title, artist: track.artist, album: track.album)
            let matches = sources[key] ?? []
            if matches.contains(.local) || (matches == [.missing] && (try? fileURL(for: track)) != nil) {
                result[track.id] = .local
            } else if matches.contains(.cloud) {
                result[track.id] = .cloud
            } else if matches == [.missing] {
                result[track.id] = .missing
            }
        }
        return result
    }

    private var artworkRetryAfter = Date.distantPast

    func artworkData(for album: LibraryAlbum) -> Data? {
        guard !Task.isCancelled, Date() >= artworkRetryAfter else { return nil }
        do {
            try loadLibraryIfNeeded()
            let key = CatalogSongLookup.normalized(album.title)
            return artworkItemsByAlbum[key]?.lazy.compactMap { item -> Data? in
                let artist = item.album.albumArtist ?? item.artist?.name ?? ""
                guard CatalogSongLookup.namesMatch(artist, album.artist) else { return nil }
                return item.artwork?.imageData
            }.first
        } catch is CancellationError {
            return nil
        } catch {
            artworkRetryAfter = Date().addingTimeInterval(60)
            return nil
        }
    }

    func fileURL(for track: LibraryTrack) throws -> URL? {
        try Task.checkCancellation()
        try loadLibraryIfNeeded()

        let metadata = Metadata(title: track.title, artist: track.artist, album: track.album)
        func usable(_ item: LocalItem) -> Bool {
            !item.isDRMProtected && item.isLocalFile && item.url.isFileURL &&
                FileManager.default.isReadableFile(atPath: item.url.path)
        }
        var matches = (mediaItemsByMetadata?[metadata] ?? []).filter(usable)
        if matches.isEmpty, track.duration.isFinite, track.duration > 0 {
            // Imported files sometimes have a different album field than MusicKit.
            // Only use a same-title/artist copy with a near-identical duration.
            let song = SongKey(title: track.title, artist: track.artist)
            matches = (mediaItemsBySong[song] ?? []).filter { item in
                usable(item) && item.duration > 0 && abs(item.duration - track.duration) <= 2
            }
        }
        let needsDisambiguation = matches.count > 1

        // A known conflicting disc/track number must not resolve to another version.
        if needsDisambiguation, track.discNumber > 0, matches.contains(where: { $0.discNumber > 0 }) {
            matches = matches.filter { $0.discNumber == track.discNumber }
        }
        if needsDisambiguation, track.trackNumber > 0, matches.contains(where: { $0.trackNumber > 0 }) {
            matches = matches.filter { $0.trackNumber == track.trackNumber }
        }
        if needsDisambiguation, track.duration.isFinite, track.duration > 0,
           matches.contains(where: { $0.duration > 0 }) {
            matches = matches.filter { $0.duration > 0 && abs($0.duration - track.duration) <= 2 }
        }

        // The same file can have multiple library references; that is still one file.
        var uniqueFiles: [String: URL] = [:]
        for item in matches {
            uniqueFiles[item.url.standardizedFileURL.path] = item.url
        }
        try Task.checkCancellation()
        guard uniqueFiles.count == 1 else { return nil }
        return uniqueFiles.values.first
    }

    private func loadLibraryIfNeeded() throws {
        guard mediaItemsByMetadata == nil else { return }
        // Keep the framework's original initialization error intact for diagnostics.
        let loadedLibrary: ITLibrary
        if let library {
            loadedLibrary = library
        } else {
            loadedLibrary = try ITLibrary(apiVersion: "1.0")
            library = loadedLibrary
        }
        let mediaItems = loadedLibrary.allMediaItems
        var index: [Metadata: [LocalItem]] = [:]
        var songIndex: [SongKey: [LocalItem]] = [:]
        var artworkIndex: [String: [ITLibMediaItem]] = [:]
        var indexedSources: [Metadata: Set<Source>] = [:]
        for item in mediaItems {
            try Task.checkCancellation()
            if item.hasArtworkAvailable {
                let album = item.album.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.title
                artworkIndex[CatalogSongLookup.normalized(album), default: []].append(item)
            }
            let metadata = Metadata(
                title: item.title,
                artist: item.artist?.name ?? "",
                album: item.album.title ?? ""
            )
            let location = item.location
            let source: Source
            if let url = location, url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) {
                source = .local
            } else if item.isCloud || item.locationType == .remote || item.locationType == .URL {
                source = .cloud
            } else if item.locationType == .file {
                source = .missing
            } else {
                source = .unknown
            }
            indexedSources[metadata, default: []].insert(source)
            guard let url = location else { continue }
            let localItem = LocalItem(
                url: url,
                isLocalFile: item.locationType == .file,
                isDRMProtected: item.isDRMProtected,
                discNumber: Int(item.album.discNumber),
                trackNumber: Int(item.trackNumber),
                duration: Double(item.totalTime) / 1000
            )
            index[metadata, default: []].append(localItem)
            songIndex[SongKey(title: item.title, artist: item.artist?.name ?? ""), default: []].append(localItem)
        }
        sources = indexedSources
        mediaItemsByMetadata = index
        mediaItemsBySong = songIndex
        artworkItemsByAlbum = artworkIndex
    }

    private struct Metadata: Hashable {
        let title: String
        let artist: String
        let album: String
    }

    private struct SongKey: Hashable {
        let title: String
        let artist: String

        init(title: String, artist: String) {
            self.title = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                       locale: .current).trimmingCharacters(in: .whitespacesAndNewlines)
            self.artist = artist.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                         locale: .current).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct LocalItem {
        let url: URL
        let isLocalFile: Bool
        let isDRMProtected: Bool
        let discNumber: Int
        let trackNumber: Int
        let duration: Double
    }
}
