import Foundation

/// Sends playback commands to the system Music app without changing its library or settings.
enum SystemMusicPlayback {
    enum State: String {
        case playing, paused, stopped, other
    }

    struct Snapshot {
        let state: State
        let position: Double
    }

    enum Failure: LocalizedError {
        case automationDenied
        case command(String)

        var errorDescription: String? {
            switch self {
            case .automationDenied: "请在“系统设置 → 隐私与安全性 → 自动化”中允许 Silver 控制“音乐”。"
            case .command(let details): details
            }
        }
    }

    static func start(_ track: LibraryTrack) async throws -> String? {
        try Task.checkCancellation()
        guard !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let duration = track.duration.isFinite && track.duration > 0 && track.duration < 100_000
            ? Int((track.duration * 1000).rounded()) : 0
        let id = try await run(["lookup", track.title, track.artist, track.album, String(duration)])
        guard !id.isEmpty else { return nil }
        try Task.checkCancellation()
        do {
            _ = try await run(["start", id])
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                try Task.checkCancellation()
                if try await snapshot(id).state == .playing { return id }
                try await Task.sleep(for: .milliseconds(120))
            } while ContinuousClock.now < deadline
        } catch {
            try? await stop(id)
            throw error
        }
        try? await stop(id)
        return nil
    }

    static func snapshot(_ id: String) async throws -> Snapshot {
        let result = try await run(["snapshot", id])
        let parts = result.split(separator: "|")
        guard parts.count == 2, let state = State(rawValue: String(parts[0])),
              let milliseconds = Double(parts[1]) else { throw Failure.command("无法读取“音乐”的播放状态。") }
        return Snapshot(state: state, position: milliseconds / 1000)
    }

    static func toggle(_ id: String) async throws { _ = try await run(["toggle", id]) }
    static func stop(_ id: String) async throws { _ = try await run(["stop", id]) }

    static func seek(_ id: String, to seconds: Double) async throws {
        guard seconds.isFinite, (0..<100_000).contains(seconds) else { return }
        _ = try await run(["seek", id, String(Int((seconds * 1000).rounded()))])
    }

    private static func run(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script, "--"] + arguments
                process.standardOutput = output
                process.standardError = output
                do {
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: result)
                    } else if result.contains("(-1743)") || result.contains("(-1744)") {
                        continuation.resume(throwing: Failure.automationDenied)
                    } else {
                        continuation.resume(throwing: Failure.command(result))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // Pass metadata as arguments so a song title can never become script source.
    private static let script = """
    on run inputs
        set operation to item 1 of inputs
        if operation is "lookup" then return my findTrack(inputs)
        set wantedID to item 2 of inputs
        if operation is not "start" and application "/System/Applications/Music.app" is not running then return "other|0"
        with timeout of 2 seconds
            tell application "/System/Applications/Music.app"
                if operation is "start" then
                    set wantedTrack to first track of library playlist 1 whose persistent ID is wantedID
                    play wantedTrack with once
                    return ""
                end if
                set playState to player state
                try
                    set activeID to persistent ID of current track
                on error number -1728
                    if playState is stopped then return "stopped|0"
                    return "other|0"
                end try
                if activeID is not wantedID then return "other|0"
                if operation is "toggle" then
                    playpause
                else if operation is "seek" then
                    set player position to ((item 3 of inputs as integer) / 1000)
                else if operation is "stop" then
                    stop
                else
                    set positionMillis to (round ((player position) * 1000)) as text
                    if playState is playing then return "playing|" & positionMillis
                    if playState is paused then return "paused|" & positionMillis
                    return "stopped|" & positionMillis
                end if
            end tell
        end timeout
        return ""
    end run

    on findTrack(inputs)
        set songTitle to item 2 of inputs
        set songArtist to item 3 of inputs
        set songAlbum to item 4 of inputs
        set songMillis to item 5 of inputs as integer
        set bestID to ""
        set bestScore to 0
        set ambiguous to false
        with timeout of 2 seconds
            tell application "/System/Applications/Music.app"
                set matches to search (library playlist 1) for songTitle only songs
                repeat with candidate in matches
                    ignoring case, diacriticals and hyphens
                        if name of candidate is songTitle and artist of candidate is songArtist then
                            set sameAlbum to songAlbum is not "" and album of candidate is songAlbum
                            set lengthMatches to songMillis > 0 and (duration of candidate * 1000) is greater than or equal to (songMillis - 2000) and (duration of candidate * 1000) is less than or equal to (songMillis + 2000)
                            if (sameAlbum and (songMillis is 0 or lengthMatches)) or lengthMatches then
                                set score to 1
                                if sameAlbum then set score to 2
                                set candidateID to persistent ID of candidate
                                if score > bestScore then
                                    set bestID to candidateID
                                    set bestScore to score
                                    set ambiguous to false
                                else if score is bestScore and candidateID is not bestID then
                                    set ambiguous to true
                                end if
                            end if
                        end if
                    end ignoring
                end repeat
            end tell
        end timeout
        if ambiguous then return ""
        return bestID
    end findTrack
    """
}
