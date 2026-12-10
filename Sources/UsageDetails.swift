import Charts
import SwiftUI

struct UsageDetails: View {
    private struct QuotaPoint {
        let reading: QuotaReading
        let segment: Int
    }

    let usage: ProviderUsage?
    let snapshotDate: Date?
    let liveQuota: [QuotaReading]
    let showsQuota: Bool
    let manual: Bool
    let tint: Color

    @State private var selectedHour: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n("Últimas 12 horas"))
                .font(.system(size: 12, weight: .semibold))

            if let usage, let end = snapshotDate {
                let start = ProviderUsage.recentStart(endingAt: end)
                if usage.recentHours.contains(where: { $0.total > 0 }) {
                    tokenChart(usage.recentHours, start: start, end: end)
                } else {
                    Text(l10n(manual ? "Sem tokens lançados no período." : "Sem tokens locais registrados no período."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                if showsQuota {
                    Divider()
                    let quotaEnd = max(end, liveQuota.last?.observedAt ?? end)
                    quotaChart(usage.recentQuota + liveQuota, start: start, end: quotaEnd)
                }
            } else {
                Text(l10n("Lendo registros…"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    private func tokenChart(_ hours: [Tokens], start: Date, end: Date) -> some View {
        let duration = ProviderUsage.secondsPerHour
        let selected = selectedHour.map {
            max(0, min(hours.count - 1, Int($0.timeIntervalSince(start) / duration)))
        }
        let peak = hours.indices.max { hours[$0].total < hours[$1].total } ?? 0
        let index = selected ?? peak
        let from = start.addingTimeInterval(Double(index) * duration)
        let tokens = hours[index]

        return VStack(alignment: .leading, spacing: 6) {
            Chart(Array(hours.indices), id: \.self) { hour in
                let time = start.addingTimeInterval(Double(hour) * duration)
                tokenBar(hours[hour], start: time, duration: duration, selected: hour == index)
            }
            .chartXScale(domain: start...end)
            .chartXAxis {
                AxisMarks(values: timeTicks(start: start, end: end)) { mark in
                    AxisTick()
                    AxisValueLabel {
                        if let date = mark.as(Date.self) { Text(shortTime(date)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let count = mark.as(Double.self) {
                            Text(count.formatted(.number.notation(.compactName).locale(regionLocale)))
                        }
                    }
                }
            }
            .chartXSelection(value: $selectedHour)
            .frame(height: 105)
            .accessibilityLabel(l10n(manual ? "Tokens manuais por hora" : "Tokens locais por hora"))

            HStack {
                Text("\(shortTime(from))–\(shortTime(from.addingTimeInterval(duration)))")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 5)
                Text(l10n("%@ tokens", number(tokens.total))).fontWeight(.semibold)
            }
            .font(.system(size: 11).monospacedDigit())

            if !manual {
                HStack(spacing: 8) {
                    tokenDetail(l10n("Entrada"), tokens.input)
                    tokenDetail(l10n("Cache"), tokens.cached)
                    tokenDetail(l10n("Saída"), tokens.output)
                }
            }
        }
    }

    private func tokenBar(_ tokens: Tokens, start: Date, duration: TimeInterval,
                          selected: Bool) -> some ChartContent {
        let end = start.addingTimeInterval(duration)
        return RectangleMark(xStart: .value(l10n("Início"), start.addingTimeInterval(180)),
                       xEnd: .value(l10n("Fim"), end.addingTimeInterval(-180)),
                       yStart: .value(l10n("Tokens"), 0.0),
                       yEnd: .value(l10n("Tokens"), Double(tokens.total)))
            .foregroundStyle(tint.opacity(selected ? 1 : 0.55))
            .accessibilityLabel(Text(l10n("%@ a %@", shortTime(start), shortTime(end))))
            .accessibilityValue(Text(l10n("%@ tokens", number(tokens.total))))
    }

    private func tokenDetail(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(number(value)).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.system(size: 10).monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func quotaChart(_ readings: [QuotaReading], start: Date, end: Date) -> some View {
        let valid = readings.filter { (start...end).contains($0.observedAt) }
        let grouped = Dictionary(grouping: valid, by: \.interval)
            .mapValues { $0.sorted { $0.observedAt < $1.observedAt } }
        let points = grouped.mapValues(plotPoints)
        let renewals = observedRenewals(in: grouped[.fiveHours] ?? [])

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(l10n("Cota usada")).font(.system(size: 11, weight: .semibold))
                Spacer()
                if !valid.isEmpty { Text(l10n("Teto de 100%")).font(.system(size: 10)).foregroundStyle(.secondary) }
            }
            if valid.isEmpty {
                Text(l10n("Aguardando leitura de cota…")).font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                Chart {
                    RuleMark(y: .value(l10n("Teto"), 1.0))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    ForEach(renewals, id: \.self) { date in
                        RuleMark(x: .value(l10n("Renovação"), date))
                            .foregroundStyle(.secondary.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    ForEach(QuotaInterval.allCases, id: \.self) { interval in
                        ForEach(Array((points[interval] ?? []).enumerated()), id: \.offset) { _, point in
                            let value = point.reading
                            LineMark(x: .value(l10n("Hora"), value.observedAt), y: .value(l10n("Cota usada"), value.used),
                                     series: .value(l10n("Trecho"), "\(interval.rawValue)-\(point.segment)"))
                                .foregroundStyle(quotaColor(interval))
                                .lineStyle(StrokeStyle(lineWidth: 1.3, dash: interval == .week ? [3, 2] : []))
                            PointMark(x: .value(l10n("Hora"), value.observedAt), y: .value(l10n("Cota usada"), value.used))
                                .foregroundStyle(quotaColor(interval))
                                .symbol(interval == .fiveHours ? .circle : .diamond)
                                .symbolSize(11)
                                .accessibilityLabel(l10n("%@ às %@", interval.label, shortTime(value.observedAt)))
                                .accessibilityValue(percent(value.used))
                        }
                    }
                }
                .chartXScale(domain: start...end)
                .chartYScale(domain: 0...1.04)
                .chartXAxis {
                    AxisMarks(values: timeTicks(start: start, end: end)) { mark in
                        AxisTick()
                        AxisValueLabel {
                            if let date = mark.as(Date.self) { Text(shortTime(date)) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0.0, 0.5, 1.0]) { mark in
                        AxisGridLine()
                        AxisValueLabel {
                            if let share = mark.as(Double.self) { Text(percent(share)) }
                        }
                    }
                }
                .frame(height: 90)
                .accessibilityLabel(l10n("Percentual de cota usada nas janelas de cinco horas e semana"))

                HStack(spacing: 10) {
                    ForEach(QuotaInterval.allCases, id: \.self) { interval in
                        if let latest = grouped[interval]?.last {
                            Label("\(interval.label) \(percent(latest.used))",
                                  systemImage: interval == .fiveHours ? "circle.fill" : "diamond.fill")
                                .foregroundStyle(quotaColor(interval))
                        }
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()

                if let last = valid.map(\.observedAt).max() {
                    let peak = grouped[.fiveHours]?.max { $0.used < $1.used }
                    Text(quotaNote(points: points, last: last, peak: peak, renewal: renewals.last))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func plotPoints(_ readings: [QuotaReading]) -> [QuotaPoint] {
        let bins = Dictionary(grouping: readings) { Int($0.observedAt.timeIntervalSince1970 / 600) }
        var peaks = bins.values.compactMap { $0.max { $0.used < $1.used } }
        if let latest = readings.last, !peaks.contains(latest) { peaks.append(latest) }
        peaks.sort { $0.observedAt < $1.observedAt }

        var segment = 0
        var previous: QuotaReading?
        return peaks.map { reading in
            if let prior = previous {
                let resetChange = abs((reading.resetsAt ?? .distantPast)
                    .timeIntervalSince(prior.resetsAt ?? .distantPast)) > 60
                if resetChange || reading.observedAt.timeIntervalSince(prior.observedAt) > 1800 {
                    segment += 1
                }
            }
            previous = reading
            return QuotaPoint(reading: reading, segment: segment)
        }
    }

    private func observedRenewals(in readings: [QuotaReading]) -> [Date] {
        zip(readings, readings.dropFirst()).compactMap { prior, next in
            guard let oldReset = prior.resetsAt, let newReset = next.resetsAt,
                  newReset.timeIntervalSince(oldReset) > 60,
                  prior.observedAt <= oldReset, oldReset <= next.observedAt,
                  next.used < prior.used else { return nil }
            return oldReset
        }
    }

    private func quotaNote(points: [QuotaInterval: [QuotaPoint]], last: Date,
                           peak: QuotaReading?, renewal: Date?) -> String {
        guard points.values.contains(where: { $0.count > 1 }) else {
            return l10n("Última leitura às %@.", shortTime(last))
        }
        var parts: [String] = []
        if let peak { parts.append(l10n("Pico de 5 h %@ às %@", percent(peak.used), shortTime(peak.observedAt))) }
        if let renewal { parts.append(l10n("renovação às %@", shortTime(renewal))) }
        parts.append(l10n("leitura às %@", shortTime(last)))
        return parts.joined(separator: " · ")
    }

    private func quotaColor(_ interval: QuotaInterval) -> Color {
        interval == .fiveHours ? tint : .secondary
    }

    private func timeTicks(start: Date, end: Date) -> [Date] {
        (0...3).map { start.addingTimeInterval(Double($0) * end.timeIntervalSince(start) / 3) }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)).locale(regionLocale))
    }

    private func number(_ value: Int64) -> String {
        value.formatted(.number.locale(regionLocale))
    }
}
