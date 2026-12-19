import Foundation
import Darwin

enum QuotaProvider: String, CaseIterable, Sendable {
    case codex
    case antigravity
    case claude

    var command: String {
        switch self {
        case .codex: "codex"
        case .antigravity: "agy"
        case .claude: "claude"
        }
    }
}

struct QuotaWindow: Encodable, Sendable {
    let remaining: Double
    let resetsAt: Date?
    let observedAt: Date?

    init?(remaining: Double?, resetsAt: Date?, observedAt: Date? = nil) {
        guard let remaining, (0...1).contains(remaining) else { return nil }
        self.remaining = remaining
        self.observedAt = observedAt
        // Providers may use the Unix epoch for windows with no active reset.
        self.resetsAt = resetsAt.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    func isHistorical(at now: Date) -> Bool {
        guard let observedAt else { return false }
        return now.timeIntervalSince(observedAt) >= 3600 || (resetsAt.map { $0 <= now } ?? false)
    }
}

struct QuotaReport: Encodable, Sendable {
    let fiveHours: QuotaWindow?
    let weekly: QuotaWindow?
    let updated: Date
}

enum QuotaError: String, Error, Encodable {
    case missingCLI, unsupportedCLI, unavailable, timeout, invalidResponse

    func message(for provider: QuotaProvider) -> String {
        switch self {
        case .missingCLI: l10n("Executável %@ indisponível", provider.command)
        case .unsupportedCLI:
            switch provider {
            case .antigravity: l10n("O AGY precisa da versão 1.1.11 ou mais recente")
            case .claude: l10n("Atualize o Claude Code ou abra /usage para obter a leitura.")
            case .codex: l10n("Cota indisponível. Confira a sessão do %@.", provider.command)
            }
        case .timeout: l10n("A consulta demorou mais que o esperado")
        case .unavailable, .invalidResponse: l10n("Cota indisponível. Confira a sessão do %@.", provider.command)
        }
    }
}

enum QuotaClient {
    private struct CodexReply: Decodable {
        struct Limits: Decodable {
            struct Window: Decodable {
                let usedPercent: Double
                let windowDurationMins: Int?
                let resetsAt: Double?

                var quota: QuotaWindow? {
                    QuotaWindow(remaining: 1 - usedPercent / 100,
                                resetsAt: resetsAt.map { Date(timeIntervalSince1970: $0) })
                }
            }
            let limitId: String?
            let primary: Window?
            let secondary: Window?
        }
        let rateLimits: Limits
        let rateLimitsByLimitId: [String: Limits]?
    }

    private struct AntigravityReply: Decodable {
        struct UsageCommand: Decodable {
            struct Payload: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let window: String
                        let remainingFraction: Double?
                        let resetTime: String?
                    }
                    let name: String
                    let buckets: [Bucket]
                }
                let groups: [Group]
            }
            let name: String
            let data: Payload
        }
        let command: UsageCommand
    }

    private static func findExecutable(for provider: QuotaProvider) -> String? {
        let env = ProcessInfo.processInfo.environment
        let envKey = switch provider {
        case .codex: "CODEX_EXE"
        case .antigravity: "AGY_EXE"
        case .claude: "CLAUDE_EXE"
        }
        if let configured = env[envKey], !configured.isEmpty {
            guard configured.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: configured) else { return nil }
            return configured
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var directories = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        if let path = env["PATH"] {
            for entry in path.split(separator: ":") where entry.hasPrefix("/") {
                let dir = String(entry)
                if !directories.contains(dir) { directories.append(dir) }
            }
        }
        return directories
            .map { "\($0)/\(provider.command)" }
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    static func fetch(_ provider: QuotaProvider) throws -> QuotaReport {
        let executable = findExecutable(for: provider)
        switch provider {
        case .codex, .antigravity:
            guard let executable else { throw QuotaError.missingCLI }
            return try provider == .codex ? readCodex(executable) : readAntigravity(executable)
        case .claude:
            guard let executable else {
                if let cached = try? ClaudeQuota.read() { return cached }
                throw QuotaError.missingCLI
            }
            do {
                return try readClaude(executable)
            } catch {
                if let cached = try? ClaudeQuota.read() { return cached }
                throw error
            }
        }
    }

    private static func readClaude(_ executable: String) throws -> QuotaReport {
        let child = try QuotaProcess(
            executable,
            ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
             "--verbose", "--no-session-persistence", "--safe-mode"],
            withInput: true
        )
        try child.send([
            "type": "control_request", "request_id": "1",
            "request": ["subtype": "initialize"],
        ])
        let initData = try child.controlReply(to: "1")
        struct InitReply: Decodable { let capabilities: [String]? }
        let initReply = try? JSONDecoder().decode(InitReply.self, from: initData)
        guard initReply?.capabilities?.contains("get_usage_detached_v1") == true else {
            child.closeInput()
            throw QuotaError.unsupportedCLI
        }
        try child.send([
            "type": "control_request", "request_id": "2",
            "request": ["subtype": "get_usage", "skip_behaviors": true],
        ])
        let usageData = try child.controlReply(to: "2")
        child.closeInput()
        return try ClaudeQuota.decodeLive(usageData)
    }

    private static func readCodex(_ executable: String) throws -> QuotaReport {
        let child = try QuotaProcess(executable, ["app-server", "--stdio"], withInput: true)
        try child.send([
            "id": 1, "method": "initialize",
            "params": ["clientInfo": ["name": "monitor_tokens", "version": "1.1.0"]],
        ])
        _ = try child.reply(to: 1)
        try child.send(["method": "initialized"])
        try child.send(["id": 2, "method": "account/rateLimits/read",
                        "params": ["excludeResetCreditDetails": true]])
        return try decodeCodex(child.reply(to: 2))
    }

    static func decodeCodex(_ data: Data) throws -> QuotaReport {
        let result = try JSONDecoder().decode(CodexReply.self, from: data)
        let limits = result.rateLimitsByLimitId?["codex"] ?? result.rateLimits
        let windows = [limits.primary, limits.secondary].compactMap { $0 }
        guard limits.limitId == nil || limits.limitId == "codex" else { throw QuotaError.invalidResponse }
        return QuotaReport(fiveHours: windows.first { $0.windowDurationMins == 300 }?.quota,
                           weekly: windows.first { $0.windowDurationMins == 10_080 }?.quota,
                           updated: Date())
    }

    private static func readAntigravity(_ executable: String) throws -> QuotaReport {
        let probe = try QuotaProcess(executable, ["--version"], timeout: 5)
        let version = String(decoding: try probe.output(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingPrefix("v")
            .split(separator: ".")
        // Older AGY versions can treat /usage as a prompt. Only probe versions with native quota JSON.
        guard version.count >= 3, let major = Int(version[0]), let minor = Int(version[1]),
              let patch = Int(version[2].prefix(while: \.isNumber)), (major, minor, patch) >= (1, 1, 11) else {
            throw QuotaError.unsupportedCLI
        }
        let child = try QuotaProcess(executable, ["-p", "/usage", "--output-format", "json", "--print-timeout", "12s"])
        return try decodeAntigravity(child.output())
    }

    static func decodeAntigravity(_ data: Data) throws -> QuotaReport {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let command = try decoder.decode(AntigravityReply.self, from: data).command
        guard command.name == "usage" || command.name == "quota",
              let gemini = command.data.groups.first(where: {
                  $0.name.localizedCaseInsensitiveContains("gemini")
              }) else { throw QuotaError.invalidResponse }

        func quota(_ window: String) -> QuotaWindow? {
            guard let bucket = gemini.buckets.first(where: { $0.window == window }) else { return nil }
            let reset = bucket.resetTime.flatMap {
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                    ?? (try? Date.ISO8601FormatStyle().parse($0))
            }
            return QuotaWindow(remaining: bucket.remainingFraction, resetsAt: reset)
        }
        return QuotaReport(fiveHours: quota("5h"), weekly: quota("weekly"), updated: Date())
    }
}

private final class QuotaProcess {
    private let child = Process()
    private let input: FileHandle?
    private let read: FileHandle
    private let deadline: TimeInterval
    private let exited = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var eof = false
    private var bytesRead = 0
    private var inputClosed = false

    init(_ executable: String, _ arguments: [String], withInput: Bool = false, timeout: TimeInterval = 18) throws {
        let stdin = withInput ? Pipe() : nil
        let stdout = Pipe()
        input = stdin?.fileHandleForWriting
        if let input { _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) }
        read = stdout.fileHandleForReading
        deadline = ProcessInfo.processInfo.systemUptime + timeout
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let executableDir = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        var pathEntries = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in [executableDir, "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] {
            if !dir.isEmpty, !pathEntries.contains(dir) { pathEntries.append(dir) }
        }
        environment["PATH"] = pathEntries.joined(separator: ":")
        child.environment = environment
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        child.currentDirectoryURL = FileManager.default.temporaryDirectory
        child.standardInput = stdin.map { $0 as Any } ?? FileHandle.nullDevice
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let exited = self.exited
        child.terminationHandler = { _ in exited.signal() }
        try child.run()
        // The child holds these ends. Closing the parent's copies lets reads see EOF.
        try? stdin?.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
    }

    deinit {
        closeInput()
        try? read.close()
        if child.isRunning { child.terminate() }
    }

    func closeInput() {
        guard !inputClosed else { return }
        inputClosed = true
        try? input?.close()
    }

    func send(_ message: [String: Any]) throws {
        guard let input else { throw QuotaError.unavailable }
        let line = try JSONSerialization.data(withJSONObject: message) + Data([10])
        try input.write(contentsOf: line)
    }

    func reply(to id: Int) throws -> Data {
        while !eof || !buffer.isEmpty {
            if let end = buffer.firstIndex(of: 10) ?? (eof ? buffer.endIndex : nil) {
                let line = buffer.prefix(upTo: end)
                buffer.removeFirst(line.count + (end == buffer.endIndex ? 0 : 1))
                guard let envelope = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      envelope["id"] as? Int == id else { continue }
                guard let result = envelope["result"], JSONSerialization.isValidJSONObject(result) else {
                    throw QuotaError.unavailable
                }
                return try JSONSerialization.data(withJSONObject: result)
            }
            try readMore()
        }
        throw QuotaError.unavailable
    }

    func controlReply(to requestId: String) throws -> Data {
        while !eof || !buffer.isEmpty {
            if let end = buffer.firstIndex(of: 10) ?? (eof ? buffer.endIndex : nil) {
                let line = buffer.prefix(upTo: end)
                buffer.removeFirst(line.count + (end == buffer.endIndex ? 0 : 1))
                guard let envelope = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      envelope["type"] as? String == "control_response",
                      let response = envelope["response"] as? [String: Any],
                      response["request_id"] as? String == requestId else { continue }
                guard response["subtype"] as? String == "success",
                      let result = response["response"],
                      result is [String: Any],
                      JSONSerialization.isValidJSONObject(result) else {
                    throw QuotaError.unavailable
                }
                return try JSONSerialization.data(withJSONObject: result)
            }
            try readMore()
        }
        throw QuotaError.unavailable
    }

    func output() throws -> Data {
        while !eof { try readMore() }
        let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        guard exited.wait(timeout: .now() + remaining) == .success else { throw QuotaError.timeout }
        guard child.terminationStatus == 0 else { throw QuotaError.unavailable }
        return buffer
    }

    private func readMore() throws {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw QuotaError.timeout }
        var descriptor = pollfd(fd: read.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&descriptor, 1, Int32((remaining * 1000).rounded(.up)))
        guard ready > 0 else { throw ready == 0 ? QuotaError.timeout : QuotaError.unavailable }
        var chunk = [UInt8](repeating: 0, count: 16_384)
        let count = chunk.withUnsafeMutableBytes { Darwin.read(read.fileDescriptor, $0.baseAddress, $0.count) }
        guard count >= 0 else { throw QuotaError.unavailable }
        if count == 0 { eof = true; return }
        bytesRead += count
        guard bytesRead <= 4_194_304 else { throw QuotaError.invalidResponse }
        buffer.append(contentsOf: chunk.prefix(count))
    }
}
