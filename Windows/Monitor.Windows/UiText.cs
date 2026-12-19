using System.Globalization;
using TokenMonitor.Core;

namespace TokenMonitor.Windows;

internal static class UiText
{
    private static readonly Dictionary<string, string> Portuguese = new()
    {
        ["Token Monitor"] = "Monitor de Tokens", ["AI usage and limits"] = "Uso e limites de IA",
        ["Open Token Monitor"] = "Abrir Monitor de Tokens", ["Refresh"] = "Atualizar", ["Settings"] = "Ajustes",
        ["Launch at sign-in"] = "Abrir ao iniciar sessão", ["Quit"] = "Sair", ["Close"] = "Fechar",
        ["Limits"] = "Limites", ["Local tokens"] = "Tokens locais", ["Today"] = "Hoje",
        ["Last 7 days"] = "Últimos 7 dias", ["Last 12 hours"] = "Últimas 12 horas",
        ["Input"] = "Entrada", ["Cache"] = "Cache", ["Output"] = "Saída", ["Manual"] = "Manual",
        ["5 hours"] = "5 horas", ["Week"] = "Semana", ["Quota used"] = "Cota usada",
        ["Resets {0}"] = "Renova {0}", ["Checked {0}"] = "Consultado às {0}",
        ["Updated {0}"] = "Atualizado às {0}", ["Checking…"] = "Consultando…",
        ["Reading session history…"] = "Lendo o histórico de sessões…",
        ["Refresh failed. Try again."] = "Falha ao atualizar. Tente novamente.",
        ["No usage recorded in this period."] = "Sem uso registrado neste período.",
        ["No usage recorded in the last 12 hours."] = "Sem uso registrado nas últimas 12 horas.",
        ["Some session files could not be read."] = "Não foi possível ler alguns arquivos de sessão.",
        ["No quota history yet."] = "Ainda não há histórico de cota.",
        ["Remaining quota and next reset"] = "Cota restante e próxima renovação",
        ["Account limits and local usage"] = "Cotas e uso local",
        ["Local usage today"] = "Uso local de hoje",
        ["No local usage. Open a Claude Code session."] = "Sem uso local. Abra uma sessão no Claude Code.",
        ["Local providers update immediately."] = "As fontes locais são atualizadas na hora.",
        ["Local sessions on this PC"] = "Sessões locais deste PC",
        ["Period"] = "Período", ["Resets today at {0}"] = "Renova hoje às {0}",
        ["Click tray icon to close"] = "Clique no ícone para fechar",
        ["100% limit"] = "Teto de 100%",
        ["Remaining quota"] = "Cota restante",
        ["Connect Claude Code quotas"] = "Conectar cotas do Claude Code",
        ["Quota setup guide"] = "Guia de configuração",
        ["Last Claude Code reading: {0}"] = "Última leitura do Claude Code: {0}",
        ["Open /usage in Claude Code for the first reading."] = "Abra /usage no Claude Code para obter a primeira leitura.",
        ["Waiting for a new reading"] = "Aguardando nova leitura",
        ["Previous reading"] = "Leitura anterior",
        ["Start a new Claude Code session and send a message."] = "Abra uma nova sessão no Claude Code e envie uma mensagem.",
        ["Claude Code already has a status line. See the setup guide to connect it."] = "O Claude Code já tem uma barra de status. Consulte o guia para conectá-la.",
        ["Could not configure Claude Code quotas."] = "Não foi possível configurar as cotas do Claude Code.",
        ["Enable providers in Settings to view local usage."] = "Ative provedores nos Ajustes para ver o consumo local.",
        ["Install the native CLI to read quotas."] = "Instale o CLI nativo para consultar cotas.",
        ["Antigravity CLI 1.1.11 or later is required."] = "O CLI do Antigravity precisa da versão 1.1.11 ou posterior.",
        ["Update Claude Code or open /usage to read your quota."] = "Atualize o Claude Code ou abra /usage para obter a leitura.",
        ["The quota check timed out."] = "A consulta de cota demorou mais que o esperado.",
        ["Quota unavailable. Check your CLI session."] = "Cota indisponível. Confira a sessão do CLI.",
        ["Local providers"] = "Provedores locais", ["Manual providers"] = "Provedores manuais",
        ["Provider name"] = "Nome do provedor", ["Add"] = "Adicionar", ["Remove"] = "Remover",
        ["Tokens"] = "Tokens", ["Record"] = "Registrar", ["Save"] = "Salvar", ["Cancel"] = "Cancelar",
        ["Pick a provider and enter a positive whole number."] = "Selecione um provedor e informe um total inteiro maior que zero.",
        ["Enter a unique provider name."] = "Informe um nome de provedor único.",
        ["Could not save settings."] = "Não foi possível salvar os ajustes.",
        ["Could not change sign-in startup."] = "Não foi possível alterar a abertura automática."
    };

    public static string Tr(string text) =>
        CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "pt" && Portuguese.TryGetValue(text, out var translated)
            ? translated : text;

    public static string F(string text, object value) => string.Format(CultureInfo.CurrentCulture, Tr(text), value);

    public static string QuotaStatus(Provider provider, QuotaState state) => Tr(state switch
    {
        QuotaState.MissingCli => "Install the native CLI to read quotas.",
        QuotaState.UnsupportedCli => provider == Provider.Claude
            ? "Update Claude Code or open /usage to read your quota."
            : "Antigravity CLI 1.1.11 or later is required.",
        QuotaState.TimedOut => "The quota check timed out.",
        _ => "Quota unavailable. Check your CLI session."
    });
}
