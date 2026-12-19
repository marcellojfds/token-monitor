import SwiftUI

struct QuotaStatus {
    var report: QuotaReport?
    var error: QuotaError?
    var checking = false
    var lastAttempt: Date?
    var history: [QuotaReading] = []
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published var snapshot: UsageSnapshot?
    @Published var refreshing = false
    @Published var pinned = false
    @Published var localListHeightLimit: CGFloat = 530
    @Published private(set) var quotas: [QuotaProvider: QuotaStatus] = [:]
    @Published private(set) var preferences = ProviderPreferences.load()
    @Published private(set) var recentlyEnabled: LocalSource?
    private var pendingRefresh = false
    private let reader = UsageReader()
    private let queue = DispatchQueue(label: "br.com.local.monitor-tokens.scan", qos: .utility)

    func refresh(force: Bool = false) {
        if force { refreshQuotas(force: true) }
        guard !refreshing else { return }
        refreshing = true
        let reader = self.reader
        let preferences = self.preferences
        queue.async { [weak self] in
            let result = reader.snapshot(force: force, preferences: preferences)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.snapshot = result
                self.refreshing = false
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh()
                }
            }
        }
    }

    func setEnabled(_ enabled: Bool, for source: LocalSource) {
        guard preferences.enabled.contains(source) != enabled else { return }
        if enabled {
            preferences.enabled.insert(source)
            recentlyEnabled = source
        } else {
            preferences.enabled.remove(source)
            if recentlyEnabled == source { recentlyEnabled = nil }
        }
        preferencesChanged()
        if enabled, QuotaProvider(rawValue: source.rawValue) != nil { refreshQuotas(force: true) }
    }

    func addManual(named name: String) -> Bool {
        guard preferences.addManual(named: name) else { return false }
        preferencesChanged()
        return true
    }

    func removeManual(_ id: UUID) {
        preferences.manual.removeAll { $0.id == id }
        preferencesChanged()
    }

    func recordManual(_ tokens: Int64, for id: UUID) -> Bool {
        guard preferences.record(tokens, for: id) else { return false }
        preferencesChanged()
        return true
    }

    private func preferencesChanged() {
        preferences.save()
        if refreshing { pendingRefresh = true }
        else { refresh() }
    }

    private func isEnabled(_ provider: QuotaProvider) -> Bool {
        preferences.enabled.contains { $0.rawValue == provider.rawValue }
    }

    func refreshQuotas(force: Bool = false) {
        for provider in QuotaProvider.allCases where isEnabled(provider) {
            var status = quotas[provider] ?? QuotaStatus()
            let now = Date()
            guard !status.checking, force || status.lastAttempt.map({ now.timeIntervalSince($0) >= 120 }) != false
                else { continue }
            status.lastAttempt = now
            status.checking = true
            quotas[provider] = status
            Task.detached(priority: .utility) { [weak self] in
                let result = Result { try QuotaClient.fetch(provider) }
                    .mapError { $0 as? QuotaError ?? .invalidResponse }
                await self?.finishQuota(provider, result)
            }
        }
    }

    private func finishQuota(_ provider: QuotaProvider, _ result: Result<QuotaReport, QuotaError>) {
        guard var status = quotas[provider] else { return }
        status.checking = false
        switch result {
        case .success(let report):
            status.report = report
            status.error = nil
            let start = ProviderUsage.recentStart(endingAt: .now)
            status.history.removeAll { $0.observedAt < start }
            for interval in QuotaInterval.allCases {
                if let window = interval == .fiveHours ? report.fiveHours : report.weekly {
                    let reading = QuotaReading(interval: interval, observedAt: window.observedAt ?? report.updated,
                                               used: 1 - window.remaining, resetsAt: window.resetsAt)
                    if !status.history.contains(reading), reading.observedAt >= start { status.history.append(reading) }
                }
            }
        case .failure(let error):
            status.error = error
        }
        quotas[provider] = status
    }
}

struct Dashboard: View {
    private enum LocalProvider: Hashable {
        case source(LocalSource)
        case manual(UUID)
    }

    @ObservedObject var model: DashboardModel
    let openSettings: () -> Void
    let onSizeChanged: (CGSize) -> Void
    @State private var localTokens = false
    @State private var showWeek = false
    @State private var expandedProvider: LocalProvider?
    @State private var localListHeight: CGFloat = 333

    private var localOnlySources: [LocalSource] {
        let sources = LocalSource.allCases.filter {
            model.preferences.enabled.contains($0) && QuotaProvider(rawValue: $0.rawValue) == nil
        }
        guard let recent = model.recentlyEnabled, sources.contains(recent) else { return sources }
        return [recent] + sources.filter { $0 != recent }
    }

    private var showsHomeUsage: Bool {
        !localOnlySources.isEmpty || !model.preferences.manual.isEmpty
    }

    private let codexColor = Color(light: 0x146a53, dark: 0x6de0b9)
    private let geminiColor = Color(light: 0x3b59b4, dark: 0x9eafff)
    private let claudeColor = Color(light: 0x99512d, dark: 0xefab81)
    private let kimiColor = Color(light: 0x775281, dark: 0xd4a9de)
    private let manualColor = Color(light: 0x51667b, dark: 0xaac7dc)

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n("Monitor de Tokens")).font(.system(size: 17, weight: .semibold))
                    Text(l10n(localTokens ? "Sessões locais deste Mac" :
                                        showsHomeUsage ? "Cotas e uso local" : "Cota restante e próxima renovação"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.refresh(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(localTokens ? model.refreshing : model.quotas.values.contains { $0.checking })
                .help(l10n("Atualizar agora"))
                .accessibilityLabel(l10n("Atualizar agora"))
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n("Ajustes"))
                .accessibilityLabel(l10n("Ajustes"))
            }

            Picker(l10n("Painel"), selection: $localTokens) {
                Text(l10n("Limites")).tag(false)
                Text(l10n("Tokens locais")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel(l10n("Painel"))

            if localTokens {
                HStack {
                    Text(l10n("Período")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Picker(l10n("Período"), selection: $showWeek) {
                        Text(l10n("Hoje")).tag(false)
                        Text(l10n("Últimos 7 dias")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel(l10n("Período"))
                    .frame(maxWidth: 182)
                }
            }
            if localTokens || showsHomeUsage {
                usageCards
            } else {
                quotaCards
            }

            HStack {
                if localTokens || showsHomeUsage { Text(statusLine) }
                Spacer()
                Text(l10n(model.pinned ? "Clique no ícone para fechar" : "Clique no ícone para fixar"))
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(14)
        .frame(width: 333)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: model.recentlyEnabled) { _, source in
            if source != nil { localTokens = false }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChanged($0) }
    }

    @ViewBuilder
    private var quotaCards: some View {
        if model.preferences.enabled.contains(.codex) {
            QuotaCard(name: LocalSource.codex.name, icon: LocalSource.codex.icon,
                      tint: codexColor, provider: .codex, status: model.quotas[.codex])
        }
        if model.preferences.enabled.contains(.antigravity) {
            QuotaCard(name: LocalSource.antigravity.name, icon: LocalSource.antigravity.icon,
                      tint: geminiColor, provider: .antigravity, status: model.quotas[.antigravity])
        }
        if model.preferences.enabled.contains(.claude) {
            QuotaCard(name: LocalSource.claude.name, icon: LocalSource.claude.icon,
                      tint: claudeColor, provider: .claude, status: model.quotas[.claude])
        }
        if !showsHomeUsage && !model.preferences.enabled.contains(where: { QuotaProvider(rawValue: $0.rawValue) != nil }) {
            Text(l10n("Ative um provedor em Ajustes para ver o consumo."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var usageCards: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 11) {
                    if !localTokens {
                        Text(l10n("Uso local de hoje"))
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("home-usage")
                    }
                    ForEach(localTokens ? LocalSource.allCases.filter { model.preferences.enabled.contains($0) } : localOnlySources) { source in
                        localCard(.source(source), name: source.name, icon: source.icon,
                                  tint: color(for: source), usage: model.snapshot?.usage(for: source),
                                  quotaProvider: QuotaProvider(rawValue: source.rawValue))
                    }
                    ForEach(model.preferences.manual) { source in
                        localCard(.manual(source.id), name: source.name, icon: "pencil",
                                  tint: manualColor, usage: model.snapshot?.manual?[source.id],
                                  quotaProvider: nil, manual: true)
                    }
                    if !localTokens {
                        quotaCards
                    } else if model.preferences.enabled.isEmpty && model.preferences.manual.isEmpty {
                        Text(l10n("Use Ajustes para ativar um provedor."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { localListHeight = height }
                }
            }
            .frame(height: min(localListHeight, model.localListHeightLimit))
            .onChange(of: localTokens) { _, isLocal in
                if !isLocal { proxy.scrollTo("home-usage", anchor: .top) }
            }
            .onChange(of: model.recentlyEnabled) { _, source in
                guard let source else { return }
                DispatchQueue.main.async { proxy.scrollTo(LocalProvider.source(source), anchor: .top) }
            }
            .onChange(of: expandedProvider) { _, provider in
                guard let provider else { return }
                DispatchQueue.main.async { proxy.scrollTo(provider, anchor: .top) }
            }
        }
    }

    private func localCard(_ provider: LocalProvider, name: String, icon: String, tint: Color,
                           usage: ProviderUsage?, quotaProvider: QuotaProvider?, manual: Bool = false) -> some View {
        let expanded = expandedProvider == provider
        return VStack(alignment: .leading, spacing: 5) {
            ProviderCard(name: name, icon: icon, tint: tint, usage: usage, showWeek: localTokens && showWeek,
                         expanded: expanded, manual: manual,
                         isClaude: provider == .source(.claude), claudeQuota: model.quotas[.claude]) {
                expandedProvider = expanded ? nil : provider
            }
            if expanded {
                UsageDetails(usage: usage, snapshotDate: model.snapshot?.updated,
                             liveQuota: quotaProvider.flatMap { model.quotas[$0]?.history } ?? [],
                             showsQuota: quotaProvider != nil, manual: manual, tint: tint)
            }
        }
        .id(provider)
    }

    private func color(for source: LocalSource) -> Color {
        switch source {
        case .codex: codexColor
        case .antigravity: geminiColor
        case .claude: claudeColor
        case .kimi: kimiColor
        case .grok: .indigo
        case .openCode: .teal
        case .qwen: .purple
        }
    }

    private var statusLine: String {
        if model.refreshing { return l10n("Atualizando…") }
        guard let updated = model.snapshot?.updated else { return l10n("Aguardando dados…") }
        return l10n("Atualizado às %@", shortTime(updated))
    }
}

private struct QuotaCard: View {
    let name: String
    let icon: String
    let tint: Color
    let provider: QuotaProvider
    let status: QuotaStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint).frame(width: 17).accessibilityHidden(true)
                Text(name).font(.system(size: 12, weight: .semibold))
                Spacer()
                if status?.checking == true {
                    ProgressView().controlSize(.mini).accessibilityLabel(l10n("Consultando cota"))
                }
            }

            QuotaSummary(tint: tint, provider: provider, status: status)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(tint.opacity(0.07))
                .strokeBorder(tint.opacity(0.18), lineWidth: 1)
        }
    }

}

private struct QuotaSummary: View {
    let tint: Color
    let provider: QuotaProvider
    let status: QuotaStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                window(QuotaInterval.fiveHours.label, status?.report?.fiveHours)
                window(QuotaInterval.week.label, status?.report?.weekly)
            }

            Text(footer).font(.system(size: 10)).foregroundStyle(.secondary)
                .lineLimit(provider == .claude ? 2 : 1).help(footer)
        }
    }

    private var footer: String {
        if let report = status?.report {
            let isCached = report.fiveHours?.observedAt != nil || report.weekly?.observedAt != nil
            if provider == .claude && isCached {
                let updated = Calendar.current.isDateInToday(report.updated) ? shortTime(report.updated)
                    : report.updated.formatted(.dateTime.day().month().hour().minute().locale(regionLocale))
                return l10n("Última leitura do Claude Code: %@", updated)
            }
            return l10n(status?.error == nil ? "Consultado às %@" : "Falha na atualização · leitura às %@",
                        shortTime(report.updated))
        }
        return status?.error?.message(for: provider) ?? l10n("Consultando cota…")
    }

    private func window(_ name: String, _ quota: QuotaWindow?) -> some View {
        let historical = quota?.isHistorical(at: .now) == true
        let accent = historical ? Color.secondary : tint
        return VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            Text(quota.map { $0.remaining.formatted(.percent.precision(.fractionLength(0...1)).locale(regionLocale)) } ?? "—")
                .font(.system(size: 22, weight: .semibold).monospacedDigit())
                .foregroundStyle(quota == nil ? Color.secondary : accent)
                .lineLimit(1)
            GeometryReader { area in
                Capsule().fill(accent.opacity(0.12))
                    .overlay(alignment: .leading) {
                        Capsule().fill(accent).frame(width: area.size.width * (quota?.remaining ?? 0))
                    }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
            Text(resetLabel(quota)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                .minimumScaleFactor(0.85)
            if historical {
                Text(l10n("Leitura anterior")).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func resetLabel(_ quota: QuotaWindow?) -> String {
        guard let quota else { return l10n(status?.report == nil ? "Sem dados" : "Cota não informada") }
        guard let reset = quota.resetsAt else { return l10n("Sem horário informado") }
        if reset <= .now {
            return l10n(quota.observedAt == nil ? "Renovação a confirmar" : "Aguardando nova leitura")
        }
        if Calendar.current.isDateInToday(reset) { return l10n("Renova hoje às %@", shortTime(reset)) }
        let day = reset.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(regionLocale))
        return l10n("Renova %@ às %@", day, shortTime(reset))
    }
}

private struct ProviderCard: View {
    let name: String
    let icon: String
    let tint: Color
    let usage: ProviderUsage?
    let showWeek: Bool
    let expanded: Bool
    let manual: Bool
    let isClaude: Bool
    let claudeQuota: QuotaStatus?
    let onToggle: () -> Void

    private var counts: Tokens? {
        showWeek ? usage?.week : usage?.days.last
    }

    var body: some View {
        Button(action: onToggle) { summary }
            .buttonStyle(.plain)
            .accessibilityHint(l10n(expanded ? "Recolhe o gráfico do provedor" : "Abre o gráfico das últimas 12 horas"))
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if manual {
                    Text(l10n("Manual")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if let usage, usage.unreadable > 0 {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .help(l10n("Leitura parcial dos registros locais"))
                        .accessibilityLabel(l10n("Leitura parcial dos registros locais"))
                }
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(counts.map { number($0.total) } ?? "—")
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .minimumScaleFactor(0.65)
                        .contentTransition(.numericText())
                    Text(l10n("tokens")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 2)
                if let usage, usage.week.total > 0 {
                    weekBars(usage.days)
                }
            }

            if !manual, let counts, counts.total > 0 {
                HStack(spacing: 10) {
                    detail(l10n("Entrada"), counts.input)
                    detail(l10n("Cache"), counts.cached)
                        .help(l10n("Tokens em cache já incluídos na entrada"))
                    detail(l10n("Saída"), counts.output)
                }
            } else if counts?.total ?? 0 == 0 {
                Text(l10n(usage == nil && !manual ? "Lendo registros…" :
                          manual ? "Sem lançamentos manuais no período" :
                          isClaude && usage?.week.total == 0 ? "Sem uso local. Abra uma sessão no Claude Code." :
                          "Sem registros locais no período"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(height: 27, alignment: .center)
            }
            if isClaude {
                Divider()
                Text(l10n("Cota restante")).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                QuotaSummary(tint: tint, provider: .claude, status: claudeQuota)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(tint.opacity(0.07))
                .strokeBorder(tint.opacity(0.18), lineWidth: 1)
        }
    }

    private func detail(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(number(value)).fontWeight(.medium).monospacedDigit()
        }
        .font(.system(size: 10))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 27, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func weekBars(_ days: [Tokens]) -> some View {
        let maxValue = Double(max(1, days.map(\.total).max() ?? 0))
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(days.indices, id: \.self) { index in
                let selected = showWeek || index == days.count - 1
                Capsule()
                    .fill(tint.opacity(selected ? 0.8 : 0.37))
                    .frame(width: 5, height: max(2.5, 23 * Double(days[index].total) / maxValue))
            }
        }
        .frame(height: 23, alignment: .bottom)
        .help(l10n("Tokens por dia nos últimos 7 dias, da esquerda para a direita"))
        .accessibilityHidden(true)
    }

    private func number(_ value: Int64) -> String {
        value.formatted(.number.locale(regionLocale))
    }
}

private extension Color {
    init(light: UInt32, dark: UInt32) {
        self = Color(nsColor: NSColor(name: nil) { appearance in
            let useDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = useDark ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255,
                           green: CGFloat((value >> 8) & 0xff) / 255,
                           blue: CGFloat(value & 0xff) / 255, alpha: 1)
        })
    }
}
