import Foundation

/// Only Silver's library IDs are stored. Nothing is written back to Music.
struct UnavailableTracks {
    private static let key = "SilverUnavailableTrackIDs"
    private let defaults: UserDefaults
    private(set) var ids: Set<String>

    init(defaults: UserDefaults = .standard, logURL: URL? = nil) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.key)
        if let stored, defaults.bool(forKey: "SilverQuickSkipMigrated") {
            ids = Set(stored)
            return
        }
        let url = logURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Silver/playback.log")
        let log = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        if let stored {
            // In 1.22.0 switching songs during a system retry could leave a failed
            // song unrecorded even after Music reported it unavailable.
            ids = Set(stored)
            if !stored.isEmpty, let start = log.range(of: " phase=library-filter ") {
                let recent = String(log[start.lowerBound...])
                let missed = recent.split(separator: "\n").compactMap { line -> String? in
                    let fields = line.split(separator: " ", maxSplits: 4)
                    guard fields.count == 5, fields[1] == "phase=system-music-unavailable",
                          fields[3].hasPrefix("id=") else { return nil }
                    return String(fields[3].dropFirst(3))
                }
                ids.formUnion(Self.previousFailures(in: recent).intersection(missed))
            }
        } else {
            ids = Self.previousFailures(in: log)
        }
        save()
        defaults.set(true, forKey: "SilverQuickSkipMigrated")
    }

    mutating func hide(_ id: String) {
        if ids.insert(id).inserted { save() }
    }

    mutating func restore() {
        ids.removeAll()
        save() // An empty list also records that migration is finished.
    }

    private func save() {
        defaults.set(ids.sorted(), forKey: Self.key)
    }

    // Old versions logged each fallback separately. A failed preparation alone is
    // insufficient: playback or a local copy may still have succeeded.
    static func previousFailures(in log: String) -> Set<String> {
        var failed = Set<String>()
        var pending: String?
        var confirmed: String?
        for line in log.split(separator: "\n") {
            if let attempt = pending {
                pending = nil
                if line.contains("\"domain\": \"MPMusicPlayerControllerErrorDomain\""),
                   line.contains("\"code\": 6,") || line.hasSuffix("\"code\": 6]") {
                    confirmed = attempt
                }
            }
            let parts = line.split(separator: " ", maxSplits: 4)
            guard parts.count == 5, parts[0].hasSuffix("Z"), parts[2].hasPrefix("generation="),
                  parts[3].hasPrefix("id="), parts[4].hasPrefix("song=") else { continue }
            let id = String(parts[3].dropFirst(3))
            guard !id.isEmpty else { continue }
            let attempt = "\(parts[2]) \(id)"
            switch parts[1] {
            case "phase=prepare-single":
                confirmed = nil
            case "phase=play-single-without-prepare-failed", "phase=play-single-failed":
                pending = attempt
            case "phase=local-file-unavailable", "phase=local-file-rejected":
                if confirmed == attempt { failed.insert(id) }
                confirmed = nil
            case "phase=playing", "phase=local-playing", "phase=system-music-playing", "phase=catalog-playing":
                failed.remove(id)
                confirmed = nil
            default: break
            }
        }
        return failed
    }
}
