import Darwin
import Foundation
import SQLite3

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw TestFailure(description: message) }
}

@main
struct UsageTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.startOfDay(for: Date()).addingTimeInterval(8 * 3600)
        let recent = now.addingTimeInterval(-5_400)
        let yesterday = calendar.startOfDay(for: now).addingTimeInterval(-60)
        let old = now.addingTimeInterval(-8 * 86_400)
        let future = now.addingTimeInterval(60)
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func unix(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

        func write(_ contents: String, to path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }

        func grok(_ date: Date, id: String, update: String = "turn_completed") -> String {
            """
            {"timestamp":\(date.timeIntervalSince1970),"method":"_x.ai/session/update","params":{"update":{"sessionUpdate":"\(update)","prompt_id":"\(id)","usage":{"inputTokens":100,"cachedReadTokens":75,"outputTokens":20,"totalTokens":120}}}}
            """
        }

        let grokPath = "grok/sessions/project/first/updates.jsonl"
        try write([
            grok(recent, id: "real-turn"), grok(yesterday, id: "previous-day"),
            grok(recent, id: "context", update: "agent_thought_chunk"),
            grok(future, id: "future"), grok(old, id: "old"), "{partial"
        ].joined(separator: "\n"), to: grokPath)
        try write(grok(recent, id: "real-turn"), to: "grok/sessions/project/fork/updates.jsonl")

        let qwen = """
        {"uuid":"generated","timestamp":"\(format.string(from: recent))","type":"assistant","usageMetadata":{"promptTokenCount":85,"cachedContentTokenCount":55,"candidatesTokenCount":4,"thoughtsTokenCount":11,"totalTokenCount":100}}
        {"uuid":"ignore","timestamp":"\(format.string(from: recent))","type":"system","usageMetadata":{"totalTokenCount":5000}}
        {"uuid":"bad-date","timestamp":"invalid","type":"assistant","usageMetadata":{"totalTokenCount":100}}
        """
        try write(qwen, to: "qwen/projects/project/chats/session.jsonl")
        try write(qwen, to: "qwen/tmp/project/chats/copy.jsonl")
        try write(qwen.replacingOccurrences(of: "generated", with: "wrong-directory"), to: "qwen/projects/project/other.jsonl")

        try write("""
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(format.string(from: recent))","input_tokens":15,"cache_read_tokens":4,"output_tokens":5}
        """, to: "gemini/antigravity/brain/session/.system_generated/logs/transcript.jsonl")

        try write("""
        {"type":"assistant","timestamp":"\(format.string(from: recent))","message":{"id":"first","model":"claude","usage":{"input_tokens":20,"cache_read_input_tokens":8,"cache_creation_input_tokens":3,"output_tokens":5}}}
        """, to: "claude/projects/project/session.jsonl")

        try write("""
        {"type":"usage.record","usageScope":"turn","time":\(unix(recent)),"usage":{"inputOther":20,"inputCacheRead":8,"inputCacheCreation":3,"output":5}}
        """, to: "kimi/sessions/session/wire.jsonl")

        let openCode = root.appendingPathComponent("opencode.db")
        let openCodeLegacy = root.appendingPathComponent("opencode-legacy.db")
        let counts = #"{"tokens":{"input":100,"output":20,"reasoning":4,"cache":{"read":60,"write":16}}}"#
        try database(at: openCode, sql: """
            PRAGMA journal_mode=WAL;
            CREATE TABLE session (id TEXT, fork_session_id TEXT, time_created INTEGER);
            CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('base', NULL, \(unix(old))), ('fork', 'base', \(unix(recent) + 1));
            INSERT INTO session_message VALUES
              ('first','base','assistant',\(unix(recent)),'\(counts)'),
              ('duplicate','fork','assistant',\(unix(recent)),'\(counts)'),
              ('user','base','user',\(unix(recent)),'\(counts)'),
              ('stale','base','assistant',\(unix(old)),'\(counts)'),
              ('future','base','assistant',\(unix(future)),'\(counts)'),
              ('empty','base','assistant',\(unix(recent)),'{}');
            """) {
                let reader = UsageReader(antigravityStorage: root.appendingPathComponent("gemini"),
                                         claudeHome: root.appendingPathComponent("claude"),
                                         kimiHome: root.appendingPathComponent("kimi"),
                                         grokHome: root.appendingPathComponent("grok"),
                                         qwenHome: root.appendingPathComponent("qwen"), openCodeDatabase: openCode)
                let disabled = reader.snapshot(now: now, calendar: calendar, preferences: ProviderPreferences(enabled: []))
                try expect(disabled.grok == nil && disabled.openCode == nil && disabled.qwen == nil, "Collectors must be opt-in")
                let legacy = try JSONDecoder().decode(ProviderPreferences.self, from: Data(#"{"enabled":["antigravity","kimi"],"manual":[]}"#.utf8))
                try expect(legacy.enabled == [.antigravity, .kimi], "v1.3 preferences must still decode")
                var preferences = ProviderPreferences(enabled: [.antigravity, .claude, .kimi, .grok, .openCode, .qwen])
                try expect(preferences.addManual(named: "Grok"), "Manual entries still work alongside automatic Grok data")
                let manualID = preferences.manual[0].id
                try expect(preferences.record(200, for: manualID, at: recent), "Manual reading must be accepted")
                let result = reader.snapshot(now: now, calendar: calendar, preferences: preferences)
                try expect(result.grok?.week == Tokens(input: 200, cached: 150, output: 40, total: 240), "Grok must count completed turns only and deduplicate forks")
                try expect(result.grok?.recentHours[10].total == 120, "Grok timestamps must drive hourly buckets")
                try expect(result.grok?.days[5].total == 120, "Grok readings must be grouped by calendar day")
                try expect(result.qwen?.week == Tokens(input: 85, cached: 55, output: 4, total: 100), "Qwen must honor recorded totals and deduplicate copies")
                try expect(result.openCode?.week == Tokens(input: 176, cached: 76, output: 24, total: 200), "OpenCode must read WAL, count cache and reasoning once and skip inherited messages")
                try expect(result.antigravity.week.total == 24 && result.claude?.week.total == 36 && result.kimi?.week.total == 36, "Existing AGY, Claude and Kimi collectors must still work")
                try expect(result.manual?[manualID]?.week.total == 200, "Manual Grok readings must be preserved")
                let saved = reader.snapshot(now: now, calendar: calendar, preferences: preferences)
                try expect(saved.grok?.week == result.grok?.week, "Cached files must preserve totals")
                try write(grok(recent, id: "new-turn"), to: grokPath)
                let refreshed = reader.snapshot(now: now, calendar: calendar, preferences: preferences)
                try expect(refreshed.grok?.week.total == 240 && refreshed.grok?.days[5].total == 0 &&
                           refreshed.grok?.days[6].total == 240, "Replacing a transcript must refresh cached buckets")
            }

        try database(at: openCodeLegacy, sql: """
            CREATE TABLE message (time_created INTEGER, data TEXT);
            INSERT INTO message VALUES (\(unix(recent)), '{"role":"assistant","tokens":{"input":30,"output":2,"reasoning":1,"cache":{"read":10,"write":0}}}');
            INSERT INTO message VALUES (\(unix(recent)), '{"role":"user","tokens":{"input":1000}}');
            """) {
                let reader = UsageReader(openCodeDatabase: openCodeLegacy)
                let result = reader.snapshot(now: now, calendar: calendar, preferences: ProviderPreferences(enabled: [.openCode]))
                try expect(result.openCode?.week == Tokens(input: 40, cached: 10, output: 3, total: 43), "OpenCode v1 database must still work")
            }

        let missing = root.appendingPathComponent("not-created.db")
        let empty = UsageReader(openCodeDatabase: missing).snapshot(preferences: ProviderPreferences(enabled: [.openCode]))
        try expect(empty.openCode?.week.total == 0 && !FileManager.default.fileExists(atPath: missing.path), "An absent database must stay absent")
        try checkClaudeQuota(home: root.appendingPathComponent("claude-config"), now: now)
        print("Usage and Claude quota tests passed")
    }

    private static func checkClaudeQuota(home: URL, now: Date) throws {
        let reset = Int(now.timeIntervalSince1970) + 3600
        let payload = Data("""
            {
              "session_id": "private-session",
              "rate_limits": {
                "five_hour": {"used_percentage": 32, "resets_at": \(reset)},
                "seven_day": {"used_percentage": 68, "resets_at": \(reset + 86_400)}
              }
            }
            """.utf8)
        let connected = try ClaudeQuota.connect(executable: "/Test User's App/MonitorDeTokens", in: home)
        try expect(connected, "A clean profile must accept the Claude integration")
        let settings = home.appendingPathComponent("settings.json")
        let inserted = try String(contentsOf: settings, encoding: .utf8)
        try expect(inserted.contains("--claude-statusline"), "The installed status command must invoke the capture")
        let captured = try ClaudeQuota.capture(payload, to: home, now: now)
        try expect(captured?.contains("5h") == true, "Claude's status line should report the available quota")
        let statusFile = home.appendingPathComponent("token-monitor-quota.json")
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: statusFile.path)
        let report = try ClaudeQuota.read(from: home, stateFile: nil, now: now)
        try expect(abs((report.fiveHours?.remaining ?? 0) - 0.68) < 0.0001 &&
                   abs((report.weekly?.remaining ?? 0) - 0.32) < 0.0001, "Local quotas must display percent remaining")
        let later = now.addingTimeInterval(3601)
        let previous = try ClaudeQuota.read(from: home, stateFile: nil, now: later)
        try expect(previous.fiveHours?.resetsAt.map { $0 < later } == true &&
                   previous.fiveHours?.isHistorical(at: later) == true &&
                   previous.weekly?.resetsAt.map { $0 > later } == true,
                   "A renewed window must keep its last reading as historical")
        let withoutQuotas = try ClaudeQuota.capture(Data(#"{"session_id":"first-render"}"#.utf8), to: home, now: now)
        let saved = try String(contentsOf: home.appendingPathComponent("token-monitor-quota.json"), encoding: .utf8)
        try expect(withoutQuotas == nil && !saved.contains("session_id"), "Only quota fields are stored, and empty updates preserve valid data")
        let native = home.appendingPathComponent(".claude.json")
        let fetched = now.addingTimeInterval(120)
        let weeklyReset = fetched.addingTimeInterval(86400).ISO8601Format()
        let nativeCache = """
            {"oauthAccount":{"accountUuid":"test-account"},
             "cachedUsageUtilization":{"accountUuid":"test-account","fetchedAtMs":\(Int64(fetched.timeIntervalSince1970 * 1000)),
             "utilization":{"five_hour":null,"seven_day":{"utilization":4,"resets_at":"\(weeklyReset)"}}}}
            """
        try nativeCache.write(to: native, atomically: true, encoding: .utf8)
        let combined = try ClaudeQuota.read(from: home, stateFile: native, now: fetched)
        try expect(combined.fiveHours?.observedAt == now && combined.weekly?.observedAt == fetched &&
                   combined.weekly?.remaining == 0.96, "The newest observation is selected independently per window")
        try FileManager.default.removeItem(at: statusFile)
        let offline = try ClaudeQuota.read(from: home, stateFile: native, now: later)
        try expect(offline.fiveHours == nil && offline.weekly?.remaining == 0.96 && offline.updated == fetched,
                   "The native file works without an active session or status line")
        let mismatched = nativeCache.replacingOccurrences(of: #""oauthAccount":{"accountUuid":"test-account"}"#,
                                                          with: #""oauthAccount":{"accountUuid":"another-account"}"#)
        try mismatched.write(to: native, atomically: true, encoding: .utf8)
        let wrongAccount = try? ClaudeQuota.read(from: home, stateFile: native, now: later)
        try expect(wrongAccount == nil, "A cache from a previous account must be ignored")
        let custom = Data(#"{"statusLine":{"type":"command","command":"custom-status"},"theme":"dark"}"#.utf8)
        try custom.write(to: settings)
        let replaced = try ClaudeQuota.connect(executable: "/Test/MonitorDeTokens", in: home)
        let preserved = try Data(contentsOf: settings)
        try expect(!replaced && preserved == custom, "An existing status line must be preserved")

        let nullResetCache = """
            {"oauthAccount":{"accountUuid":"test-account"},
             "cachedUsageUtilization":{"accountUuid":"test-account","fetchedAtMs":\(Int64(fetched.timeIntervalSince1970 * 1000)),
             "utilization":{"five_hour":{"utilization":0,"utilization_precise":0,"resets_at":null},
             "seven_day":{"utilization":17,"utilization_precise":16.2,"resets_at":"\(weeklyReset)"}}}}
            """
        try nullResetCache.write(to: native, atomically: true, encoding: .utf8)
        let idleNative = try ClaudeQuota.read(from: home, stateFile: native, now: later)
        try expect(idleNative.fiveHours?.remaining == 1.0 && idleNative.fiveHours?.resetsAt == nil &&
                   abs((idleNative.weekly?.remaining ?? 0) - 0.838) < 0.0001,
                   "Native cache must preserve idle 5h window with null reset and precise utilization")

        let livePayload = Data("""
            {
              "rate_limits_available": true,
              "rate_limits": {
                "five_hour": {"utilization": 0, "utilization_precise": 0, "resets_at": null},
                "seven_day": {"utilization": 17, "utilization_precise": 16.2, "resets_at": "\(weeklyReset)"}
              }
            }
            """.utf8)
        let liveDecoded = try ClaudeQuota.decodeLive(livePayload, now: later)
        try expect(liveDecoded.fiveHours?.remaining == 1.0 && liveDecoded.fiveHours?.resetsAt == nil &&
                   liveDecoded.fiveHours?.observedAt == nil && liveDecoded.weekly?.observedAt == nil &&
                   abs((liveDecoded.weekly?.remaining ?? 0) - 0.838) < 0.0001,
                   "Live Claude payload must use precise utilization and omit observedAt")

        do {
            _ = try ClaudeQuota.decodeLive(Data(#"{"rate_limits_available":false}"#.utf8), now: later)
            throw TestFailure(description: "rate_limits_available: false must throw QuotaError.unavailable")
        } catch let error as QuotaError {
            try expect(error == .unavailable, "Expected QuotaError.unavailable for unavailable rate limits")
        }

        try checkClaudeLiveFetch(root: home.deletingLastPathComponent(), weeklyReset: weeklyReset)
    }

    private static func checkClaudeLiveFetch(root: URL, weeklyReset: String) throws {
        let env = ProcessInfo.processInfo.environment
        let prevExe = env["CLAUDE_EXE"]
        let prevConfig = env["CLAUDE_CONFIG_DIR"]
        defer {
            if let prevExe { setenv("CLAUDE_EXE", prevExe, 1) } else { unsetenv("CLAUDE_EXE") }
            if let prevConfig { setenv("CLAUDE_CONFIG_DIR", prevConfig, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") }
        }

        let isolatedConfig = root.appendingPathComponent("claude-live-isolated")
        try FileManager.default.createDirectory(at: isolatedConfig, withIntermediateDirectories: true)
        setenv("CLAUDE_CONFIG_DIR", isolatedConfig.path, 1)

        func writeMockCLI(name: String, script: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        let supported = try writeMockCLI(name: "mock-claude-supported.sh", script: """
            #!/bin/sh
            while IFS= read -r line; do
                case "$line" in
                    *'"initialize"'*)
                        printf '%s\\n' '{"type":"control_response","response":{"subtype":"success","request_id":"1","response":{"capabilities":["get_usage_detached_v1"]}}}'
                        ;;
                    *'"get_usage"'*)
                        printf '%s\\n' '{"type":"control_response","response":{"subtype":"success","request_id":"2","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":25,"utilization_precise":24.5,"resets_at":null},"seven_day":{"utilization":17,"utilization_precise":16.2,"resets_at":"\(weeklyReset)"}}}}}'
                        ;;
                esac
            done
            """)
        setenv("CLAUDE_EXE", supported.path, 1)
        let fetched = try QuotaClient.fetch(.claude)
        try expect(fetched.fiveHours?.observedAt == nil && fetched.weekly?.observedAt == nil &&
                   abs((fetched.fiveHours?.remaining ?? 0) - 0.755) < 0.0001 &&
                   abs((fetched.weekly?.remaining ?? 0) - 0.838) < 0.0001,
                   "QuotaClient.fetch(.claude) must return live quota with no cache files")

        let unsupported = try writeMockCLI(name: "mock-claude-unsupported.sh", script: """
            #!/bin/sh
            while IFS= read -r line; do
                case "$line" in
                    *'"initialize"'*)
                        printf '%s\\n' '{"type":"control_response","response":{"subtype":"success","request_id":"1","response":{"capabilities":[]}}}'
                        ;;
                esac
            done
            """)
        setenv("CLAUDE_EXE", unsupported.path, 1)
        do {
            _ = try QuotaClient.fetch(.claude)
            throw TestFailure(description: "Unsupported CLI without cache must throw QuotaError.unsupportedCLI")
        } catch let error as QuotaError {
            try expect(error == .unsupportedCLI, "Expected QuotaError.unsupportedCLI without cache")
        }

        let missingPath = root.appendingPathComponent("does-not-exist-claude").path
        setenv("CLAUDE_EXE", missingPath, 1)
        do {
            _ = try QuotaClient.fetch(.claude)
            throw TestFailure(description: "Missing CLI without cache must throw QuotaError.missingCLI")
        } catch let error as QuotaError {
            try expect(error == .missingCLI, "Expected QuotaError.missingCLI without cache")
        }

        // Write a valid status cache and verify both unsupported and missing CLIs fall back to it.
        let futureReset = Date().addingTimeInterval(3600).timeIntervalSince1970
        let statusData = Data(#"{"rate_limits":{"seven_day":{"used_percentage":40,"resets_at":\#(futureReset)}}}"#.utf8)
        _ = try ClaudeQuota.capture(statusData, to: isolatedConfig, now: Date())

        setenv("CLAUDE_EXE", unsupported.path, 1)
        let fallbackUnsupported = try QuotaClient.fetch(.claude)
        try expect(fallbackUnsupported.weekly?.observedAt != nil &&
                   abs((fallbackUnsupported.weekly?.remaining ?? 0) - 0.6) < 0.0001,
                   "Unsupported CLI must fall back to local cache when available")

        setenv("CLAUDE_EXE", missingPath, 1)
        let fallbackMissing = try QuotaClient.fetch(.claude)
        try expect(fallbackMissing.weekly?.observedAt != nil &&
                   abs((fallbackMissing.weekly?.remaining ?? 0) - 0.6) < 0.0001,
                   "Missing CLI must fall back to local cache when available")
    }

    private static func database(at url: URL, sql: String, check: () throws -> Void) throws {
        var database: OpaquePointer?
        let status = sqlite3_open(url.path, &database)
        defer { sqlite3_close(database) }
        try expect(status == SQLITE_OK, "Could not create the fixture database")
        try expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "Could not write the fixture database")
        try check()
    }
}
