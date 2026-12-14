import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: DashboardModel
    let close: () -> Void

    @State private var name = ""
    @State private var duplicate = false
    @State private var claudeFeedback: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(l10n("Provedores locais")) {
                    ForEach(LocalSource.allCases) { source in
                        Toggle(isOn: Binding(
                            get: { model.preferences.enabled.contains(source) },
                            set: { model.setEnabled($0, for: source) }
                        )) {
                            Label(source.name, systemImage: source.icon)
                        }
                    }
                    Text(l10n("Lê os registros de sessão neste Mac.")).foregroundStyle(.secondary)
                    if model.preferences.enabled.contains(.claude) {
                        Button(l10n("Conectar cotas do Claude Code"), action: connectClaude)
                        if let claudeFeedback { Text(claudeFeedback).foregroundStyle(.secondary) }
                        Link(l10n("Guia das cotas do Claude Code"),
                             destination: URL(string: "https://github.com/marcellojfds/token-monitor/blob/main/docs/install-macos.md#claude-code-account-quotas")!)
                    }
                }

                Section(l10n("Provedores manuais")) {
                    HStack {
                        TextField(l10n("Nome do provedor"), text: $name)
                            .onSubmit { add(name) }
                        Button(l10n("Adicionar")) { add(name) }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if duplicate {
                        Text(l10n("Já existe um provedor com esse nome.")).foregroundStyle(.red)
                    }
                    ForEach(model.preferences.manual) { provider in
                        ManualProviderRow(provider: provider, model: model)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button(l10n("Fechar"), action: close).keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 450, height: 510)
    }

    private func connectClaude() {
        guard let executable = Bundle.main.executablePath else { return }
        do {
            let connected = try ClaudeQuota.connect(executable: executable)
            claudeFeedback = l10n(connected
                ? "Abra uma nova sessão no Claude Code e envie uma mensagem."
                : "O Claude Code já tem uma barra de status. Consulte o guia para conectá-la.")
            if connected { model.refreshQuotas(force: true) }
        } catch {
            claudeFeedback = l10n("Não foi possível configurar as cotas do Claude Code.")
        }
    }

    private func add(_ value: String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        duplicate = !model.addManual(named: value)
        if !duplicate { name = "" }
    }
}

private struct ManualProviderRow: View {
    let provider: ManualProvider
    @ObservedObject var model: DashboardModel
    @State private var amount = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(provider.name).fontWeight(.semibold)
                Spacer()
                Button(role: .destructive) { model.removeManual(provider.id) } label: {
                    Image(systemName: "minus.circle")
                }
                .help(l10n("Remover %@", provider.name))
                .accessibilityLabel(l10n("Remover %@", provider.name))
            }
            HStack {
                TextField(l10n("Total de tokens"), text: $amount).onSubmit(record)
                Button(l10n("Registrar"), action: record)
                    .disabled(amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if invalid {
                Text(l10n("Informe um total inteiro de tokens maior que zero.")).foregroundStyle(.red)
            }
        }
    }

    private func record() {
        let value = Int64(amount.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let value, model.recordManual(value, for: provider.id) else { invalid = true; return }
        invalid = false
        amount = ""
    }
}
