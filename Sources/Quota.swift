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

    init?(remaining: Double?, resetsAt: Date?) {
        guard let remaining, (0...1).contains(remaining) else { return nil }
        self.remaining = remaining
        // Providers may use the Unix epoch for windows with no active reset.
        self.resetsAt = resetsAt.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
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
        if provider == .claude { return l10n("Conecte as cotas em Ajustes e envie uma mensagem no Claude Code.") }
        return switch self {
        case .missingCLI: l10n("Executável %@ indisponível", provider.command)
        case .unsupportedCLI: l10n("O AGY precisa da versão 1.1.11 ou mais recente")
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

    static func fetch(_ provider: QuotaProvider) throws -> QuotaReport {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let executable = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
            .map { "\($0)/\(provider.command)" }
            .first(where: FileManager.default.isExecutableFile(atPath:))
        switch provider {
        case .codex, .antigravity:
            guard let executable else { throw QuotaError.missingCLI }
            return try provider == .codex ? readCodex(executable) : readAntigravity(executable)
        case .claude: return try ClaudeQuota.read()
        }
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

    init(_ executable: String, _ arguments: [String], withInput: Bool = false, timeout: TimeInterval = 18) throws {
        let stdin = withInput ? Pipe() : nil
        let stdout = Pipe()
        input = stdin?.fileHandleForWriting
        if let input { _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) }
        read = stdout.fileHandleForReading
        deadline = ProcessInfo.processInfo.systemUptime + timeout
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
        try? input?.close()
        try? read.close()
        if child.isRunning { child.terminate() }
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
        guard bytesRead <= 1_048_576 else { throw QuotaError.invalidResponse }
        buffer.append(contentsOf: chunk.prefix(count))
    }
}
