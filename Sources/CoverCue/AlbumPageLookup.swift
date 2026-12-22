import Foundation

/// Resolves imported library metadata to a single public Apple album edition.
actor AlbumPageLookup {
    static let shared = AlbumPageLookup()

    private struct Entry {
        let pageURL: URL?
        let artworkURL: URL?
        let date: Date
    }
    private struct Response: Decodable { let results: [Result] }
    private struct Result: Decodable {
        let collectionName: String?
        let artistName: String?
        let collectionViewUrl: URL?
        let artworkUrl100: URL?
    }

    private var cache: [String: Entry] = [:]
    private var lastRequest = Date.distantPast

    func pageURL(title: String, artist: String) async -> URL? {
        await entry(title: title, artist: artist)?.pageURL
    }

    func artworkURL(title: String, artist: String) async -> URL? {
        await entry(title: title, artist: artist)?.artworkURL
    }

    private func entry(title: String, artist: String) async -> Entry? {
        let key = title + "\u{1F}" + artist
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < 3600 { return entry }
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        do {
            // Apple's public search service has a low request limit. Rapid cover
            // changes cancel pending lookups and continue with static artwork.
            while Date().timeIntervalSince(lastRequest) < 3.2 {
                try await Task.sleep(for: .milliseconds(350))
                if let entry = cache[key], Date().timeIntervalSince(entry.date) < 3600 { return entry }
            }
            try Task.checkCancellation()
            lastRequest = Date()
            var components = URLComponents(string: "https://itunes.apple.com/search")!
            let region = Locale.current.region?.identifier ?? "US"
            components.queryItems = [
                URLQueryItem(name: "term", value: "\(title) \(artist)"),
                URLQueryItem(name: "country", value: region),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "album"),
                URLQueryItem(name: "limit", value: "12")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let results = try JSONDecoder().decode(Response.self, from: data).results
            let matches = results.filter {
                CatalogSongLookup.namesMatch($0.collectionName ?? "", title) &&
                CatalogSongLookup.namesMatch($0.artistName ?? "", artist)
            }
            let urls = Set(matches.compactMap { result -> URL? in
                guard let source = result.collectionViewUrl, source.scheme == "https",
                      source.host == "music.apple.com", source.pathComponents.contains("album") else { return nil }
                var page = URLComponents(url: source, resolvingAgainstBaseURL: false)
                page?.query = nil
                page?.fragment = nil
                return page?.url
            })
            // Multiple editions with the same title can have different covers.
            let covers = Set(matches.compactMap { result -> URL? in
                guard let url = result.artworkUrl100, let host = url.host?.lowercased(),
                      url.scheme == "https", host.hasSuffix(".mzstatic.com") else { return nil }
                return url
            })
            let entry = Entry(pageURL: urls.count == 1 ? urls.first : nil,
                              artworkURL: covers.count == 1 ? covers.first : nil, date: Date())
            if cache.count > 200 { cache.removeAll(keepingCapacity: true) }
            cache[key] = entry
            return entry
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
    }
}
