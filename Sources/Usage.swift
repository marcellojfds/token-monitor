import Foundation

struct Tokens: Equatable, Hashable, Encodable {
    var input: Int64 = 0
    var cached: Int64 = 0
    var output: Int64 = 0
    var total: Int64 = 0

    static func += (lhs: inout Self, rhs: Self) {
        lhs.input += rhs.input
        lhs.cached += rhs.cached
        lhs.output += rhs.output
        lhs.total += rhs.total
    }

    func increase(over previous: Self) -> Self {
        Self(input: max(0, input - previous.input), cached: max(0, cached - previous.cached),
             output: max(0, output - previous.output), total: max(0, total - previous.total))
    }
}

enum QuotaInterval: Int, CaseIterable, Encodable {
    case fiveHours = 300
    case week = 10_080

    var label: String { l10n(self == .fiveHours ? "5 horas" : "Semana") }
}

struct QuotaReading: Hashable, Encodable {
    let interval: QuotaInterval
    let observedAt: Date
    let used: Double
    let resetsAt: Date?
}

struct ProviderUsage: Encodable {
    static let recentHourCount = 12
    static let secondsPerHour: TimeInterval = 3600

    static func recentStart(endingAt date: Date) -> Date {
        date.addingTimeInterval(-Double(recentHourCount) * secondsPerHour)
    }

    var days = Array(repeating: Tokens(), count: 7)
    var recentHours = Array(repeating: Tokens(), count: recentHourCount)
    var recentQuota: [QuotaReading] = []
    var unreadable = 0

    var week: Tokens {
        days.reduce(into: Tokens()) { $0 += $1 }
    }
}

struct UsageSnapshot: Encodable {
    var codex: ProviderUsage
    var antigravity: ProviderUsage
    var claude: ProviderUsage?
    var kimi: ProviderUsage?
    var grok: ProviderUsage?
    var openCode: ProviderUsage?
    var qwen: ProviderUsage?
    var manual: [UUID: ProviderUsage]?
    var updated: Date

    func usage(for source: LocalSource) -> ProviderUsage? {
        switch source {
        case .codex: codex
        case .antigravity: antigravity
        case .claude: claude
        case .kimi: kimi
        case .grok: grok
        case .openCode: openCode
        case .qwen: qwen
        }
    }
}

struct Sample {
    let key: String
    let date: Date
    let tokens: Tokens
}

private struct FileUsage {
    let samples: [Sample]
    var quota: [QuotaReading] = []
}

private struct CodexTokens: Decodable {
    var input_tokens: Int64?
    var cached_input_tokens: Int64?
    var output_tokens: Int64?
    var total_tokens: Int64?

    var counts: Tokens {
        let input = max(0, input_tokens ?? 0)
        let output = max(0, output_tokens ?? 0)
        return Tokens(input: input, cached: min(input, max(0, cached_input_tokens ?? 0)),
                      output: output, total: max(input + output, total_tokens ?? 0))
    }
}

private struct CodexEvent: Decodable {
    struct Payload: Decodable {
        struct RateLimits: Decodable {
            struct Window: Decodable {
                var used_percent: Double?
                var window_minutes: Int?
                var resets_at: TimeInterval?

                func reading(at date: Date) -> QuotaReading? {
                    guard let used_percent, (0...100).contains(used_percent),
                          let window_minutes, let interval = QuotaInterval(rawValue: window_minutes) else { return nil }
                    let reset = resets_at.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                    return QuotaReading(interval: interval, observedAt: date, used: used_percent / 100, resetsAt: reset)
                }
            }
            var limit_id: String?
            var primary: Window?
            var secondary: Window?
        }

        struct Info: Decodable {
            var last_token_usage: CodexTokens?
            var total_token_usage: CodexTokens?
        }
        var type: String?
        var timestamp: String?
        var model_provider: String?
        var parent_thread_id: String?
        var forked_from_id: String?
        var response_id: String?
        var usage: CodexTokens?
        var info: Info?
        var rate_limits: RateLimits?
    }
    var type: String
    var timestamp: String
    var payload: Payload
}

private struct AntigravityStep: Decodable {
    let step_index: Int
    let type: String
    let status: String
    let created_at: String
    let model: String?
    let input_tokens: Int64?
    let cache_read_tokens: Int64?
    let output_tokens: Int64?

    var counts: Tokens {
        let cached = max(0, cache_read_tokens ?? 0)
        let input = max(0, input_tokens ?? 0) + cached
        let output = max(0, output_tokens ?? 0)
        return Tokens(input: input, cached: cached, output: output, total: input + output)
    }
}

private struct ClaudeResponse: Decodable {
    struct Message: Decodable {
        struct Usage: Decodable {
            let input_tokens: Int64?
            let cache_read_input_tokens: Int64?
            let cache_creation_input_tokens: Int64?
            let output_tokens: Int64?
        }

        let id: String?
        let model: String?
        let usage: Usage?
    }

    let type: String
    let timestamp: String?
    let requestId: String?
    let uuid: String?
    let message: Message?
}

private struct KimiUsageRecord: Decodable {
    struct Usage: Decodable {
        let inputOther: Int64?
        let inputCacheRead: Int64?
        let inputCacheCreation: Int64?
        let output: Int64?
    }

    let type: String
    let usageScope: String?
    let time: TimeInterval?
    let usage: Usage?
}

// Accessed only on the scanner's serial background queue.
final class UsageReader: @unchecked Sendable {
    private struct CachedFile {
        let modified: Date
        let size: Int
        let data: FileUsage
    }

    private let codexHome: URL
    private let antigravityStorage: URL
    private let claudeHome: URL
    private let kimiHome: URL
    private let grokHome: URL
    private let qwenHome: URL
    private let openCodeDatabase: URL
    private let decoder = JSONDecoder()
    private let iso = ISO8601DateFormatter()
    private let isoFractional = ISO8601DateFormatter()
    private var cache: [URL: CachedFile] = [:]

    init(antigravityStorage: URL? = nil, claudeHome: URL? = nil, kimiHome: URL? = nil,
         grokHome: URL? = nil, qwenHome: URL? = nil, openCodeDatabase: URL? = nil) {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        codexHome = env["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        self.antigravityStorage = antigravityStorage ?? home.appendingPathComponent(".gemini")
        self.claudeHome = claudeHome ?? env["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".claude")
        self.kimiHome = kimiHome ?? env["KIMI_CODE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".kimi-code")
        func location(_ variable: String, fallback: URL) -> URL {
            guard let path = env[variable], !path.isEmpty else { return fallback }
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        self.grokHome = grokHome ?? location("GROK_HOME", fallback: home.appendingPathComponent(".grok"))
        self.qwenHome = qwenHome ?? location("QWEN_HOME", fallback: home.appendingPathComponent(".qwen"))
        let dataHome = location("XDG_DATA_HOME", fallback: home.appendingPathComponent(".local/share"))
        let openCodeHome = dataHome.appendingPathComponent("opencode")
        let defaultDatabase = openCodeHome.appendingPathComponent("opencode.db")
        if let openCodeDatabase {
            self.openCodeDatabase = openCodeDatabase
        } else if let configured = env["OPENCODE_DB"], !configured.isEmpty {
            self.openCodeDatabase = configured.hasPrefix("/") || configured.hasPrefix("~/")
                ? location("OPENCODE_DB", fallback: defaultDatabase)
                : openCodeHome.appendingPathComponent(configured)
        } else {
            self.openCodeDatabase = defaultDatabase
        }
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func snapshot(now: Date = Date(), calendar: Calendar = .current, force: Bool = false,
                  preferences: ProviderPreferences = ProviderPreferences()) -> UsageSnapshot {
        if force { cache.removeAll() }
        let today = calendar.startOfDay(for: now)
        let firstDay = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let recentStart = ProviderUsage.recentStart(endingAt: now)
        let hour = ProviderUsage.secondsPerHour
        var checked = Set<URL>()

        func accumulate(_ tokens: Tokens, at date: Date, into usage: inout ProviderUsage) {
            guard date >= firstDay, date <= now else { return }
            let day = calendar.startOfDay(for: date)
            guard let index = calendar.dateComponents([.day], from: firstDay, to: day).day,
                  usage.days.indices.contains(index) else { return }
            usage.days[index] += tokens
            if date >= recentStart {
                let hourIndex = min(usage.recentHours.count - 1, Int(date.timeIntervalSince(recentStart) / hour))
                usage.recentHours[hourIndex] += tokens
            }
        }

        func aggregate(roots: [URL], select: (URL) -> Bool, parse: (URL) throws -> FileUsage,
                       logsInSessionDirs: Bool = false) -> ProviderUsage {
            var provider = ProviderUsage()
            var seen = Set<String>()
            var quota = Set<QuotaReading>()
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]

            func include(_ file: URL) {
                do {
                    let attributes = try file.resourceValues(forKeys: keys)
                    guard attributes.isRegularFile == true, let modified = attributes.contentModificationDate,
                          modified >= firstDay else { return }
                    let size = attributes.fileSize ?? -1
                    let data: FileUsage
                    if let previous = cache[file], previous.modified == modified, previous.size == size {
                        data = previous.data
                    } else {
                        data = try parse(file)
                        cache[file] = CachedFile(modified: modified, size: size, data: data)
                    }
                    checked.insert(file)
                    quota.formUnion(data.quota.filter { (recentStart...now).contains($0.observedAt) })
                    for sample in data.samples where sample.date >= firstDay && sample.date <= now {
                        if seen.insert(sample.key).inserted {
                            accumulate(sample.tokens, at: sample.date, into: &provider)
                        }
                    }
                } catch {
                    provider.unreadable += 1
                }
            }

            for root in roots {
                guard FileManager.default.fileExists(atPath: root.path) else { continue }
                if logsInSessionDirs {
                    do {
                        let sessions = try FileManager.default.contentsOfDirectory(at: root,
                            includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                        for session in sessions {
                            let logs = session.appendingPathComponent(".system_generated/logs")
                            let transcript = ["transcript.jsonl", "transcript_full.jsonl"]
                                .map { logs.appendingPathComponent($0) }
                                .first { FileManager.default.fileExists(atPath: $0.path) }
                            if let transcript { include(transcript) }
                        }
                    } catch {
                        provider.unreadable += 1
                    }
                    continue
                }
                guard let files = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in provider.unreadable += 1; return true }
                ) else {
                    provider.unreadable += 1
                    continue
                }
                for case let file as URL in files where select(file) {
                    include(file)
                }
            }
            provider.recentQuota = quota.sorted {
                if $0.observedAt != $1.observedAt { return $0.observedAt < $1.observedAt }
                return $0.used < $1.used
            }
            return provider
        }

        let codex = preferences.enabled.contains(.codex) ? aggregate(roots: [codexHome.appendingPathComponent("sessions"),
                                      codexHome.appendingPathComponent("archived_sessions")], select: { file in
            let name = file.lastPathComponent
            return name.hasPrefix("rollout-") && (name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"))
        }, parse: readCodex) : ProviderUsage()
        let antigravityRoots = ["antigravity/brain", "antigravity-cli/brain"]
            .map { antigravityStorage.appendingPathComponent($0) }
        let antigravity = preferences.enabled.contains(.antigravity) ? aggregate(roots: antigravityRoots,
                                    select: { _ in true }, parse: { FileUsage(samples: try readAntigravity($0)) },
                                    logsInSessionDirs: true) : ProviderUsage()
        let claude = preferences.enabled.contains(.claude)
            ? aggregate(roots: [claudeHome.appendingPathComponent("projects")],
                        select: { $0.pathExtension == "jsonl" }, parse: readClaude) : nil
        let kimi = preferences.enabled.contains(.kimi)
            ? aggregate(roots: [kimiHome.appendingPathComponent("sessions")],
                        select: { $0.lastPathComponent == "wire.jsonl" }, parse: readKimi) : nil
        let grok = preferences.enabled.contains(.grok)
            ? aggregate(roots: [grokHome.appendingPathComponent("sessions")],
                        select: { $0.lastPathComponent == "updates.jsonl" },
                        parse: { try readUsageRecords($0, decode: GrokUsageRecord.self) }) : nil
        let qwen = preferences.enabled.contains(.qwen)
            ? aggregate(roots: ["projects", "tmp"].map { qwenHome.appendingPathComponent($0) },
                        select: { $0.pathExtension == "jsonl" && $0.deletingLastPathComponent().lastPathComponent == "chats" },
                        parse: { try readUsageRecords($0, decode: QwenUsageRecord.self) }) : nil
        var openCode: ProviderUsage?
        if preferences.enabled.contains(.openCode) {
            var usage = ProviderUsage()
            if FileManager.default.fileExists(atPath: openCodeDatabase.path) {
                do {
                    let lowerBound = min(firstDay, recentStart)
                    try readOpenCodeUsage(openCodeDatabase, startingAt: lowerBound, endingAt: now) { date, tokens in
                        accumulate(tokens, at: date, into: &usage)
                    }
                } catch {
                    usage.unreadable += 1
                }
            }
            openCode = usage
        }
        let manual = preferences.manual.map { item in
            let usage = item.readings.reduce(into: ProviderUsage()) { usage, reading in
                accumulate(Tokens(total: reading.tokens), at: reading.date, into: &usage)
            }
            return (item.id, usage)
        }
        cache = cache.filter { checked.contains($0.key) }
        return UsageSnapshot(codex: codex, antigravity: antigravity, claude: claude, kimi: kimi,
                             grok: grok, openCode: openCode, qwen: qwen,
                             manual: manual.isEmpty ? nil : Dictionary(uniqueKeysWithValues: manual), updated: now)
    }

    private func date(_ value: String) -> Date? {
        isoFractional.date(from: value) ?? iso.date(from: value)
    }

    private func readUsageRecords<Record: LocalUsageRecord>(_ file: URL, decode: Record.Type) throws -> FileUsage {
        var samples: [Sample] = []
        let data = try contents(file)
        lines(in: data) { raw in
            guard let record = try? decoder.decode(decode, from: Data(raw)),
                  let sample = record.sample(parseDate: date) else { return }
            samples.append(sample)
        }
        return FileUsage(samples: samples)
    }

    private func lines(in data: Data, _ visit: (UnsafeRawBufferPointer) -> Void) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let cursor = base.advanced(by: offset)
                let length = memchr(cursor, 10, raw.count - offset).map { cursor.distance(to: $0) }
                    ?? raw.count - offset
                if length > 0 { visit(UnsafeRawBufferPointer(start: cursor, count: length)) }
                offset += length + 1
            }
        }
    }

    private func contents(_ file: URL) throws -> Data {
        guard file.pathExtension == "zst" else { return try Data(contentsOf: file) }
        let candidates = ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/opt/local/bin/zstd"]
        guard let zstd = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw CocoaError(.executableNotLoadable)
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: zstd)
        process.arguments = ["-qdc", "--", file.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private func readCodex(_ file: URL) throws -> FileUsage {
        var quota: [QuotaReading] = []
        var records: [Sample] = []
        var legacy: [Sample] = []
        var previous: Tokens?
        var sessionStart: Date?
        var isFork = false
        var isOpenAI = true
        lines(in: try contents(file)) { line in
            // The event discriminators precede the payload data in rollout JSONL.
            let header = String(decoding: line.prefix(192), as: UTF8.self)
            guard header.contains("\"token_count\"") || header.contains("\"token_usage_record\"")
                || header.contains("\"session_meta\"") else { return }
            guard let event = try? decoder.decode(CodexEvent.self, from: Data(line)),
                  let time = date(event.timestamp) else { return }
            let payload = event.payload
            if event.type == "session_meta" {
                sessionStart = payload.timestamp.flatMap(date) ?? time
                isFork = payload.parent_thread_id != nil || payload.forked_from_id != nil
                isOpenAI = payload.model_provider.map { $0.lowercased() == "openai" } ?? true
                return
            }
            if event.type == "token_usage_record" || payload.type == "token_usage_record" {
                guard let tokens = payload.usage?.counts, tokens.total > 0 else { return }
                let key = payload.response_id ?? "\(event.timestamp)|\(tokens)"
                records.append(Sample(key: "record|\(key)", date: time, tokens: tokens))
                return
            }
            guard payload.type == "token_count" else { return }
            if let limits = payload.rate_limits, limits.limit_id == "codex" || limits.limit_id == nil {
                quota.append(contentsOf: [limits.primary, limits.secondary].compactMap { $0?.reading(at: time) })
            }
            guard let info = payload.info else { return }
            let cumulative = info.total_token_usage?.counts
            if let cumulative, cumulative == previous { return }
            if let cumulative, let start = sessionStart,
               time < start || (isFork && previous == nil && time.timeIntervalSince(start) < 0.05
                   && cumulative.total > (info.last_token_usage?.counts.total ?? 0)) {
                previous = cumulative
                return
            }
            let tokens: Tokens?
            if let cumulative, let previous, cumulative.total >= previous.total {
                tokens = cumulative.increase(over: previous)
            } else {
                tokens = info.last_token_usage?.counts ?? cumulative
            }
            if let cumulative { previous = cumulative }
            guard let tokens, tokens.total > 0 else { return }
            legacy.append(Sample(key: "legacy|\(event.timestamp)|\(tokens)", date: time, tokens: tokens))
        }
        guard isOpenAI else { return FileUsage(samples: []) }
        // Rollouts with both formats report the same usage twice. Keep legacy entries
        // before the first per-response record for sessions resumed with a newer client.
        if let firstRecord = records.map(\.date).min() {
            return FileUsage(samples: records + legacy.filter { $0.date < firstRecord }, quota: quota)
        }
        return FileUsage(samples: legacy, quota: quota)
    }

    private func readClaude(_ file: URL) throws -> FileUsage {
        var samples: [String: Sample] = [:]
        lines(in: try contents(file)) { line in
            let header = String(decoding: line.prefix(512), as: UTF8.self)
            guard header.contains("\"assistant\""),
                  let response = try? decoder.decode(ClaudeResponse.self, from: Data(line)),
                  response.type == "assistant", let message = response.message,
                  message.model != "<synthetic>", let usage = message.usage,
                  let observed = response.timestamp.flatMap(date),
                  let id = message.id ?? response.uuid else { return }
            let key = "\(id)|\(response.requestId ?? "")"
            let read = max(0, usage.cache_read_input_tokens ?? 0)
            let write = max(0, usage.cache_creation_input_tokens ?? 0)
            let input = max(0, usage.input_tokens ?? 0) + read + write
            let output = max(0, usage.output_tokens ?? 0)
            let tokens = Tokens(input: input, cached: read, output: output, total: input + output)
            if tokens.total > (samples[key]?.tokens.total ?? 0) {
                samples[key] = Sample(key: key, date: observed, tokens: tokens)
            }
        }
        return FileUsage(samples: Array(samples.values))
    }

    private func readKimi(_ file: URL) throws -> FileUsage {
        var samples: [Sample] = []
        lines(in: try contents(file)) { line in
            let header = String(decoding: line.prefix(192), as: UTF8.self)
            guard header.contains("\"usage.record\""),
                  let record = try? decoder.decode(KimiUsageRecord.self, from: Data(line)),
                  record.type == "usage.record", record.usageScope == "turn",
                  let time = record.time, time > 0, let usage = record.usage else { return }
            let observed = Date(timeIntervalSince1970: time / 1000)
            let read = max(0, usage.inputCacheRead ?? 0)
            let write = max(0, usage.inputCacheCreation ?? 0)
            let input = max(0, usage.inputOther ?? 0) + read + write
            let output = max(0, usage.output ?? 0)
            guard input + output > 0 else { return }
            let tokens = Tokens(input: input, cached: read, output: output, total: input + output)
            let key = "\(file.path)|\(time)|\(tokens)"
            samples.append(Sample(key: key, date: observed, tokens: tokens))
        }
        return FileUsage(samples: samples)
    }

    private func readAntigravity(_ file: URL) throws -> [Sample] {
        var samples: [Sample] = []
        lines(in: try contents(file)) { line in
            let header = String(decoding: line.prefix(224), as: UTF8.self)
            guard header.contains("\"PLANNER_RESPONSE\""),
                  let step = try? decoder.decode(AntigravityStep.self, from: Data(line)),
                  step.type == "PLANNER_RESPONSE", step.status == "DONE",
                  let time = date(step.created_at) else { return }
            if let model = step.model, !model.isEmpty, !model.lowercased().hasPrefix("gemini") { return }
            let tokens = step.counts
            guard tokens.total > 0 else { return }
            // Forks and storage migrations can duplicate a step with or without its model ID.
            let key = "\(time.timeIntervalSince1970)|\(step.step_index)|\(tokens)"
            samples.append(Sample(key: key, date: time, tokens: tokens))
        }
        return samples
    }
}
