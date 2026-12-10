import Foundation

enum LocalSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, antigravity, claude, kimi, grok, openCode, qwen

    var id: Self { self }

    var name: String {
        switch self {
        case .codex: "OpenAI · Codex"
        case .antigravity: "Gemini · Antigravity (AGY)"
        case .claude: "Claude Code"
        case .kimi: "Kimi Code"
        case .grok: "Grok Build"
        case .openCode: "OpenCode"
        case .qwen: "Qwen Code"
        }
    }

    var icon: String {
        switch self {
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "sparkle"
        case .claude: "asterisk"
        case .kimi: "moon.stars"
        case .grok: "bolt"
        case .openCode: "terminal"
        case .qwen: "hexagon"
        }
    }
}

struct ManualReading: Codable, Sendable {
    let date: Date
    let tokens: Int64
}

struct ManualProvider: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    var readings: [ManualReading] = []
}

struct ProviderPreferences: Codable, Sendable {
    static let defaultSources: Set<LocalSource> = [.codex, .antigravity]
    private static let key = "providerPreferences"

    var enabled = Self.defaultSources
    var manual: [ManualProvider] = []

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let preferences = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return preferences
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    mutating func addManual(named name: String) -> Bool {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !manual.contains(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) else {
            return false
        }
        manual.append(ManualProvider(id: UUID(), name: cleaned))
        return true
    }

    mutating func record(_ tokens: Int64, for id: UUID, at date: Date = .now) -> Bool {
        guard tokens > 0, let index = manual.firstIndex(where: { $0.id == id }) else { return false }
        var total = tokens
        for entry in manual[index].readings {
            let result = total.addingReportingOverflow(entry.tokens)
            guard !result.overflow else { return false }
            total = result.partialValue
        }
        manual[index].readings.append(ManualReading(date: date, tokens: tokens))
        return true
    }
}
