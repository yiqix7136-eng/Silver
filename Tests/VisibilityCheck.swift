import Foundation

@main
enum VisibilityCheck {
    static func main() throws {
        let error = #"["domain": "MPMusicPlayerControllerErrorDomain", "code": 6, "userInfo": [:]]"#
        let record = { (phase: String, id: String) in
            "2026-12-15T13:10:40Z phase=\(phase) generation=4 id=\(id) song=Same title album=Album"
        }
        let failure = [record("play-single-without-prepare-failed", "a"), error,
                       record("local-file-unavailable", "a")].joined(separator: "\n")
        precondition(UnavailableTracks.previousFailures(in: failure) == ["a"])
        for phase in ["local-playing", "playing", "system-music-playing", "catalog-playing"] {
            precondition(UnavailableTracks.previousFailures(in: failure + "\n" + record(phase, "a")).isEmpty)
        }
        precondition(UnavailableTracks.previousFailures(in: failure.replacingOccurrences(of: "6,", with: "60,")).isEmpty)
        precondition(UnavailableTracks.previousFailures(in: record("local-file-unavailable", "b")).isEmpty)
        let suite = "SilverTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: url)
        }
        try failure.write(to: url, atomically: true, encoding: .utf8)
        var stored = UnavailableTracks(defaults: defaults, logURL: url)
        precondition(stored.ids == ["a"])
        stored.hide("b")
        precondition(UnavailableTracks(defaults: defaults, logURL: url).ids == ["a", "b"])
        stored.restore()
        precondition(UnavailableTracks(defaults: defaults, logURL: url).ids.isEmpty)
        let upgrade = "2026-12-15T13:10:01Z phase=library-filter total=4\n" + failure +
            "\n" + record("system-music-unavailable", "a")
        try upgrade.write(to: url, atomically: true, encoding: .utf8)
        defaults.set(["b"], forKey: "SilverUnavailableTrackIDs")
        defaults.removeObject(forKey: "SilverQuickSkipMigrated")
        var migrated = UnavailableTracks(defaults: defaults, logURL: url)
        precondition(migrated.ids == ["a", "b"])
        migrated.restore()
        precondition(UnavailableTracks(defaults: defaults, logURL: url).ids.isEmpty)
        func song(_ id: String) -> LibraryTrack {
            LibraryTrack(id: id, title: "Same", artist: "Artist", album: "Album", albumArtist: "Artist",
                         duration: 100, trackNumber: 0, discNumber: 0, isCompilation: false, year: 2000)
        }
        let albums = [
            LibraryAlbum(id: "one", title: "Album", artist: "Artist", year: 2000, tracks: [song("a"),song("b")]),
            LibraryAlbum(id: "two", title: "Other", artist: "Artist", year: 2000, tracks: [song("c")])
        ]
        let visible = MusicController.visibleAlbums(albums, excluding: ["a","c"])
        precondition(visible.count == 1 && visible.first?.tracks == [song("b")])
        precondition(MusicController.visibleAlbums(albums, excluding: ["a","b","c"]).isEmpty)
        precondition(MusicController.visibleAlbums(albums, excluding: []).flatMap(\.tracks).count == 3)
        print("Visibility, recovery and log migration checks passed")
        if CommandLine.arguments.count > 1 {
            let log = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
            let ids = UnavailableTracks.previousFailures(in: log)
            print("Migrated IDs:", ids.count)
        }
    }
}
