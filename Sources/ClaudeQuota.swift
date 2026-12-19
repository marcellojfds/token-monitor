import Foundation

enum ClaudeQuota {
    static var home: URL {
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    static var stateFile: URL {
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            return home.appendingPathComponent(".claude.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    private static let cacheName = "token-monitor-quota.json"

    static func read(from home: URL = home, stateFile: URL? = ClaudeQuota.stateFile, now: Date = .now) throws -> QuotaReport {
        let native = stateFile.map { nativeWindows(in: $0, now: now) } ?? [:]
        let status = statusWindows(in: home.appendingPathComponent(cacheName), now: now)
        let limits = native.merging(status) { saved, captured in
            (captured.observedAt ?? .distantPast) > (saved.observedAt ?? .distantPast) ? captured : saved
        }
        guard let latest = limits.values.compactMap(\.observedAt).max() else { throw QuotaError.unavailable }
        return QuotaReport(fiveHours: limits["five_hour"], weekly: limits["seven_day"], updated: latest)
    }

    private static func statusWindows(in file: URL, now: Date) -> [String: QuotaWindow] {
        guard let observed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let data = try? Data(contentsOf: file), observed <= now.addingTimeInterval(5) else { return [:] }
        return (try? windows(in: data, observedAt: min(observed, now))) ?? [:]
    }

    static func parseISO8601(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private static func usedPercentage(precise: Double?, rounded: Double?) -> Double? {
        if let precise, precise.isFinite, (0...100).contains(precise) { return precise }
        if let rounded, rounded.isFinite, (0...100).contains(rounded) { return rounded }
        return nil
    }

    static func decodeLive(_ data: Data, now: Date = .now) throws -> QuotaReport {
        struct LivePayload: Decodable {
            struct Limits: Decodable {
                struct Window: Decodable {
                    let utilization: Double?
                    let utilization_precise: Double?
                    let resets_at: String?
                }
                let five_hour: Window?
                let seven_day: Window?
            }
            let rate_limits_available: Bool?
            let rate_limits: Limits?
        }

        let payload = try JSONDecoder().decode(LivePayload.self, from: data)
        guard payload.rate_limits_available == true else { throw QuotaError.unavailable }
        guard let limits = payload.rate_limits else { throw QuotaError.invalidResponse }

        func quota(_ window: LivePayload.Limits.Window?) -> QuotaWindow? {
            guard let window,
                  let used = usedPercentage(precise: window.utilization_precise, rounded: window.utilization) else {
                return nil
            }
            let reset = window.resets_at.flatMap { $0.isEmpty ? nil : parseISO8601($0) }
            return QuotaWindow(remaining: 1 - used / 100, resetsAt: reset, observedAt: nil)
        }

        let fiveHours = quota(limits.five_hour)
        let weekly = quota(limits.seven_day)
        guard fiveHours != nil || weekly != nil else { throw QuotaError.invalidResponse }
        return QuotaReport(fiveHours: fiveHours, weekly: weekly, updated: now)
    }

    private static func nativeWindows(in file: URL, now: Date) -> [String: QuotaWindow] {
        struct State: Decodable {
            struct Cache: Decodable {
                struct Window: Decodable {
                    let utilization: Double?
                    let utilization_precise: Double?
                    let resets_at: String?
                }

                let fetchedAtMs: Double
                let accountUuid: String?
                let utilization: [String: Window?]

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    fetchedAtMs = try fields.decode(Double.self, forKey: .fetchedAtMs)
                    accountUuid = try fields.decodeIfPresent(String.self, forKey: .accountUuid)
                    let windows = try fields.nestedContainer(keyedBy: CodingKeys.self, forKey: .utilization)
                    utilization = ["five_hour": try? windows.decode(Window.self, forKey: .five_hour),
                                   "seven_day": try? windows.decode(Window.self, forKey: .seven_day)]
                }

                enum CodingKeys: String, CodingKey { case fetchedAtMs, accountUuid, utilization, five_hour, seven_day }
            }

            struct Account: Decodable { let accountUuid: String? }
            let oauthAccount: Account?
            let cachedUsageUtilization: Cache?
        }

        guard let file = try? FileHandle(forReadingFrom: file) else { return [:] }
        defer { try? file.close() }
        // The global settings file also holds unrelated user metadata. Decode only the quota projection.
        let maximumBytes = 16 * 1024 * 1024
        guard let data = try? file.read(upToCount: maximumBytes + 1), data.count <= maximumBytes,
              let state = try? JSONDecoder().decode(State.self, from: data),
              let cache = state.cachedUsageUtilization, cache.fetchedAtMs > 0,
              cache.accountUuid == nil || cache.accountUuid == state.oauthAccount?.accountUuid else { return [:] }
        let observed = Date(timeIntervalSince1970: cache.fetchedAtMs / 1000)
        guard observed <= now.addingTimeInterval(5) else { return [:] }
        return cache.utilization.compactMapValues { window in
            guard let window,
                  let used = usedPercentage(precise: window.utilization_precise, rounded: window.utilization) else {
                return nil
            }
            let reset: Date?
            if let rawReset = window.resets_at, !rawReset.isEmpty {
                guard let parsed = parseISO8601(rawReset), parsed > observed else { return nil }
                reset = parsed
            } else {
                reset = nil
            }
            return QuotaWindow(remaining: 1 - used / 100, resetsAt: reset, observedAt: min(observed, now))
        }
    }

    static func capture(_ data: Data, to home: URL = home, now: Date = .now) throws -> String? {
        let limits = try windows(in: data, observedAt: now).filter { $0.value.resetsAt.map { $0 > now } ?? false }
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

    private static func windows(in data: Data, observedAt: Date) throws -> [String: QuotaWindow] {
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
            guard window.resets_at > 0, window.resets_at <= 253_402_300_799 else { return nil }
            return QuotaWindow(remaining: 1 - window.used_percentage / 100, resetsAt: reset, observedAt: observedAt)
        }
    }
}
