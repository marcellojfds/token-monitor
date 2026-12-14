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
        let report = try ClaudeQuota.read(from: home, now: now)
        try expect(abs((report.fiveHours?.remaining ?? 0) - 0.68) < 0.0001 &&
                   abs((report.weekly?.remaining ?? 0) - 0.32) < 0.0001, "Local quotas must display percent remaining")
        let expired = try ClaudeQuota.read(from: home, now: now.addingTimeInterval(3601))
        try expect(expired.fiveHours == nil && expired.weekly != nil, "The windows must expire independently")
        let withoutQuotas = try ClaudeQuota.capture(Data(#"{"session_id":"first-render"}"#.utf8), to: home, now: now)
        let saved = try String(contentsOf: home.appendingPathComponent("token-monitor-quota.json"), encoding: .utf8)
        try expect(withoutQuotas == nil && !saved.contains("session_id"), "Only quota fields are stored, and empty updates preserve valid data")
        let custom = Data(#"{"statusLine":{"type":"command","command":"custom-status"},"theme":"dark"}"#.utf8)
        try custom.write(to: settings)
        let replaced = try ClaudeQuota.connect(executable: "/Test/MonitorDeTokens", in: home)
        let preserved = try Data(contentsOf: settings)
        try expect(!replaced && preserved == custom, "An existing status line must be preserved")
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
