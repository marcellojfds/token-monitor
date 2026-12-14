import Foundation

enum ClaudeQuota {
    static var home: URL {
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    private static let cacheName = "token-monitor-quota.json"

    static func read(from home: URL = home, now: Date = .now) throws -> QuotaReport {
        let file = home.appendingPathComponent(cacheName)
        guard let data = try? Data(contentsOf: file),
              let observedAt = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let limits = try? windows(in: data, now: now),
              !limits.isEmpty else { throw QuotaError.unavailable }
        return QuotaReport(fiveHours: limits["five_hour"], weekly: limits["seven_day"], updated: observedAt)
    }

    static func capture(_ data: Data, to home: URL = home, now: Date = .now) throws -> String? {
        let limits = try windows(in: data, now: now)
        guard !limits.isEmpty else { return nil }
        let safe: [String: [String: Double]] = limits.compactMapValues { window in
            guard let reset = window.resetsAt else { return nil }
            return ["used_percentage": (1 - window.remaining) * 100, "resets_at": reset.timeIntervalSince1970]
        }
        let snapshot = try JSONSerialization.data(withJSONObject: ["rate_limits": safe])
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try snapshot.write(to: home.appendingPathComponent(cacheName), options: .atomic)
        return ["five_hour", "seven_day"].compactMap { key in
            limits[key].map { window in
                let amount = window.remaining.formatted(.percent.precision(.fractionLength(0...1)))
                return "\(key == "five_hour" ? "5h" : "7d") \(amount)"
            }
        }.joined(separator: " · ")
    }

    // Returns false when Claude already has a different status bar command.
    static func connect(executable: String, in home: URL = home) throws -> Bool {
        let escaped = executable.replacingOccurrences(of: "'", with: "'\\''")
        let command = "'\(escaped)' --claude-statusline"
        let file = home.appendingPathComponent("settings.json").resolvingSymlinksInPath()
        let original: Data?
        do { original = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { original = nil }
        var settings: [String: Any] = [:]
        if let original {
            guard let editable = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            settings = editable
        }
        if let existing = settings["statusLine"] {
            return (existing as? [String: Any])?["command"] as? String == command
        }
        settings["statusLine"] = ["type": "command", "command": command]
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let output = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) + Data([10])
        try output.write(to: file, options: .atomic)
        return true
    }

    private static func windows(in data: Data, now: Date) throws -> [String: QuotaWindow] {
        struct Payload: Decodable {
            struct Window: Decodable {
                let used_percentage: Double
                let resets_at: Double
            }
            let rate_limits: [String: Window]

            init(from decoder: Decoder) throws {
                let root = try decoder.container(keyedBy: CodingKeys.self)
                let limits = try? root.nestedContainer(keyedBy: CodingKeys.self, forKey: .rate_limits)
                rate_limits = [CodingKeys.five_hour, .seven_day].reduce(into: [:]) { windows, key in
                    windows[key.rawValue] = try? limits?.decode(Window.self, forKey: key)
                }
            }

            enum CodingKeys: String, CodingKey { case rate_limits, five_hour, seven_day }
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return payload.rate_limits.compactMapValues { window in
            let reset = Date(timeIntervalSince1970: window.resets_at)
            guard reset > now, window.resets_at <= 253_402_300_799 else { return nil }
            return QuotaWindow(remaining: 1 - window.used_percentage / 100, resetsAt: reset)
        }
    }
}
