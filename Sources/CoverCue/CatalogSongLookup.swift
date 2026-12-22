import Foundation
import MusicKit

enum CatalogSongLookup {
    private struct PublicSearchResponse: Decodable {
        struct Item: Decodable {
            let trackId: Int?
            let trackName: String?
            let artistName: String?
            let collectionName: String?
            let trackTimeMillis: Double?
        }

        let results: [Item]
    }

    static func publicSongURL(for track: LibraryTrack, storefront: String) async -> URL? {
        guard track.duration.isFinite, track.duration > 0 else { return nil }
        let traditional = track.title.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false)
        let terms = traditional.flatMap { $0 == track.title ? nil : [$0, track.title] } ?? [track.title]
        for term in terms {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "itunes.apple.com"
            components.path = "/search"
            components.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "country", value: storefront),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "30")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let result = try? JSONDecoder().decode(PublicSearchResponse.self, from: data) else { continue }
            let matches = result.results.filter { item in
                guard let title = item.trackName, let artist = item.artistName,
                      let milliseconds = item.trackTimeMillis else { return false }
                return normalized(title) == normalized(track.title) && namesMatch(artist, track.artist) &&
                    abs(milliseconds / 1000 - track.duration) <= 2
            }
            let sameAlbum = matches.filter { namesMatch($0.collectionName ?? "", track.album) }
            let ids = Set((sameAlbum.isEmpty ? matches : sameAlbum).compactMap(\.trackId))
            if ids.count == 1, let id = ids.first, id > 0 {
                return URL(string: "https://music.apple.com/\(storefront)/song/\(id)")
            }
        }
        return nil
    }

    static func song(for source: Song) async throws -> Song? {
        var linkedID = catalogID(from: source.url)
        if linkedID == nil, source.id.rawValue.hasPrefix("i.") {
            linkedID = try? await libraryCatalogID(for: source.id)
        }
        try Task.checkCancellation()
        if let id = linkedID, id != source.id {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: id)
            if let song = try? await request.response().items.first, song.playParameters != nil {
                return song
            }
        }
        try Task.checkCancellation()

        if let isrc = source.isrc, !isrc.isEmpty {
            let request = MusicCatalogResourceRequest<Song>(matching: \.isrc, equalTo: isrc)
            let songs = (try? await request.response().items)?.filter {
                $0.id != source.id && $0.playParameters != nil
            } ?? []
            if let song = songs.first(where: { sameAlbum($0, source) }) ?? songs.first {
                return song
            }
        }
        try Task.checkCancellation()

        guard let duration = source.duration, duration.isFinite, duration > 0,
              !normalized(source.title).isEmpty, !normalized(source.artistName).isEmpty else { return nil }
        let term = "\(source.title) \(source.artistName)"
        let traditional = term.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false)
        let terms = traditional.map { $0 == term ? [term] : [term, $0] } ?? [term]
        for term in terms {
            try Task.checkCancellation()
            var search = MusicCatalogSearchRequest(term: term, types: [Song.self])
            search.limit = 15
            let songs = try await search.response().songs.filter { candidate in
                guard candidate.id != source.id, candidate.playParameters != nil,
                      let candidateDuration = candidate.duration, abs(candidateDuration - duration) <= 2,
                      normalized(candidate.title) == normalized(source.title) else { return false }
                if let expected = source.isrc, !expected.isEmpty,
                   let actual = candidate.isrc, !actual.isEmpty, actual != expected { return false }
                return namesMatch(candidate.artistName, source.artistName) ||
                    sameArtistURL(candidate.artistURL, source.artistURL)
            }
            let albumMatches = songs.filter { sameAlbum($0, source) }
            let candidates = albumMatches.isEmpty ? songs : albumMatches
            if candidates.count == 1 { return candidates.first }
            // The same recording can appear on several releases.
            if let first = candidates.first, let isrc = first.isrc, !isrc.isEmpty,
               candidates.allSatisfy({ $0.isrc == isrc }) {
                return first
            }
        }
        return nil
    }

    private struct CatalogRelationship: Decodable {
        struct Item: Decodable {
            let id: MusicItemID
            let type: String
        }

        let data: [Item]
    }

    private static func libraryCatalogID(for id: MusicItemID) async throws -> MusicItemID? {
        guard let root = URL(string: "https://api.music.apple.com/v1/me/library/songs") else { return nil }
        let url = root.appendingPathComponent(id.rawValue).appendingPathComponent("catalog")
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        let response = try await MusicDataRequest(urlRequest: request).response()
        let relationship = try JSONDecoder().decode(CatalogRelationship.self, from: response.data)
        return relationship.data.first(where: { $0.type == "songs" })?.id
    }

    static func catalogID(from url: URL?) -> MusicItemID? {
        guard let url, url.scheme == "https", url.host == "music.apple.com" else { return nil }
        let id: String?
        if url.pathComponents.contains("song") {
            id = url.lastPathComponent
        } else if url.pathComponents.contains("album") {
            id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "i" })?.value
        } else {
            return nil
        }
        guard let id, !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return MusicItemID(id)
    }

    private static func sameArtistURL(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs, lhs.host == "music.apple.com", rhs.host == "music.apple.com",
              lhs.pathComponents.contains("artist"), rhs.pathComponents.contains("artist") else { return false }
        return lhs.lastPathComponent == rhs.lastPathComponent
    }

    private static func sameAlbum(_ lhs: Song, _ rhs: Song) -> Bool {
        guard let lhs = lhs.albumTitle, let rhs = rhs.albumTitle else { return false }
        return namesMatch(lhs, rhs)
    }

    static func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalized(lhs)
        let right = normalized(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left == right || aliases(in: lhs).contains(right) || aliases(in: rhs).contains(left)
    }

    private static func aliases(in name: String) -> [String] {
        // Apple can label a bilingual artist with either name or both together.
        let pattern = #"^([\p{Latin}\d. ]+?)\s*[（(]?([\p{Han}]+)[）)]?$"#
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(
            in: name, range: NSRange(name.startIndex..., in: name)
        ) else { return [] }
        return (1...2).compactMap { index in
            Range(match.range(at: index), in: name).map { normalized(String(name[$0])) }
        }
    }

    static func normalized(_ value: String) -> String {
        let simplified = value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
        return simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
