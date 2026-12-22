import Foundation

@main
struct LocalSyncCheck {
    static func main() {
        func song(_ id: String, _ path: String? = nil, seconds: Double = 210) -> LibraryTrack {
            LibraryTrack(id: id, title: "测试", artist: "Artist", album: "Demo", albumArtist: "Artist",
                         duration: seconds, trackNumber: 1, discNumber: 1, isCompilation: false,
                         year: 2026, localURL: path.map { URL(fileURLWithPath: $0) })
        }
        let local = song("local:1", "/tmp/example.m4a")
        let duplicate = song("local:2", "/tmp/example.m4a")
        let native = song("music")
        let version = song("local:3", "/tmp/show.mp3", seconds: 301)
        let merge = LocalMusicFileResolver.merge
        precondition(merge([], [local]) == [local])
        precondition(merge([], [duplicate,local]) == [local])
        let matched = merge([native], [local, duplicate])
        precondition(matched.count == 1 && matched.first?.id == native.id && matched.first?.localURL == local.localURL)
        precondition(merge([native], [version]) == [native, version])
        precondition(merge([native], []) == [native])
        precondition(merge([], []).isEmpty)
        precondition(merge([native, song("second")], [local]).last == local)
        print("7 local sync checks passed")
    }
}
