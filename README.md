# Monitor de Tokens

Acompanhe o consumo dos seus agentes de IA na barra de menus do macOS. Passe o mouse sobre o ícone para conferir os limites disponíveis e clique em um card de **Tokens locais** para abrir o gráfico das últimas 12 horas daquele provedor.

*Monitor de Tokens is a native macOS menu-bar app for AI coding usage. It shows local token history and, where supported, remaining quota and reset times. The UI follows macOS language preferences with English and Brazilian Portuguese translations.*

## Provedores

| Provedor | Histórico local | Limites da conta |
| --- | --- | --- |
| OpenAI Codex | Histórico de sessões | Saldo e renovação de 5 h e semana, quando disponíveis no CLI |
| Gemini no Antigravity (AGY) | Histórico de sessões | Saldo e renovação de 5 h e semana, quando disponíveis no CLI |
| Claude Code, Kimi Code, Grok Build, OpenCode e Qwen Code | Histórico de sessões, ativado em Ajustes | — |
| Outros provedores | Lançamentos manuais em Ajustes | — |

Os cards mostram o total de hoje ou dos últimos sete dias. O gráfico discrimina entrada, cache e saída conforme os campos que cada CLI registra. Histórico local cobre as sessões gravadas neste Mac. O gráfico de cotas usa as leituras disponíveis, e o histórico do AGY se acumula enquanto o app estiver em execução.

## Instalar pelo código-fonte

Requer **macOS 14 Sonoma ou posterior**, em Apple Silicon ou Intel, e as ferramentas de linha de comando do Xcode. Baixe o código em **Releases** ou clone o repositório. No app **Terminal** do macOS, entre na pasta do projeto e use os comandos abaixo.

```sh
xcode-select --install  # se as ferramentas ainda não estiverem instaladas
./build.sh "$HOME/Applications/Monitor de Tokens.app"
open "$HOME/Applications"
```

No Finder, clique duas vezes em **Monitor de Tokens.app**. O ícone de gráfico aparece na barra de menus.

*On macOS, run the build from Terminal and open the resulting app in Finder. The app appears in the menu bar. A Codex session may have enough permission to compile and test the code while lacking access to the graphical desktop needed to launch the app.*

Abra **Ajustes** pela engrenagem para ativar outras fontes. Para iniciar no login, selecione **Abrir ao iniciar sessão** no menu do ícone. As cotas usam os CLIs instalados e já autenticados. Para AGY, use a versão 1.1.11 ou posterior. Os leitores de histórico também funcionam com registros das sessões de CLIs que já foram removidos do Mac.

### Se a instalação falhar

- **`SwiftUIMacros` ausente ao compilar.** Selecione uma instalação do Xcode cujo compilador e SDK funcionem juntos. Por exemplo, se a versão estável estiver em `/Applications/Xcode.app`, execute `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build.sh "$HOME/Applications/Monitor de Tokens.app"`. Se precisar especificar um SDK já instalado, o build e os testes aceitam `SDKROOT`.
- **FinderInfo ou resource fork na verificação de assinatura.** Execute o build novamente para substituir a cópia antiga por um bundle novo. Para conferir a assinatura, execute `codesign --verify --deep --strict "$HOME/Applications/Monitor de Tokens.app"`.
- **O app abre pelo Finder?** Se o Codex reportar `-10827` ou não conseguir acessar o desktop, faça a primeira abertura pelo Finder. Se o Finder também falhar, guarde a mensagem exata do macOS para identificar a causa. O ZIP de teste da release usa assinatura ad hoc. A instalação pelo código-fonte compila no próprio Mac.

## Dados e privacidade

O app calcula os gráficos no Mac. Os leitores extraem contadores, horários e identificadores de deduplicação dos registros de sessão. O monitor não envia o conteúdo das sessões nem tem serviço de telemetria. As consultas de cota usam os próprios clientes Codex e AGY. Preferências e lançamentos manuais ficam no perfil local do macOS.

| Fonte | Histórico lido |
| --- | --- |
| Codex | `~/.codex/sessions` e `archived_sessions`, com suporte a `CODEX_HOME`. Arquivos `.zst` requerem `zstd`. |
| AGY | `~/.gemini/antigravity/brain` e `~/.gemini/antigravity-cli/brain` |
| Claude Code | `~/.claude/projects`, com suporte a `CLAUDE_CONFIG_DIR` |
| Kimi Code | `~/.kimi-code/sessions`, com suporte a `KIMI_CODE_HOME` |
| Grok Build | `~/.grok/sessions`, com suporte a `GROK_HOME`. Lê turnos concluídos com uso em `updates.jsonl`. |
| OpenCode | `~/.local/share/opencode/opencode.db`, com suporte a `XDG_DATA_HOME` e `OPENCODE_DB`. Consulta de uso somente leitura. |
| Qwen Code | `~/.qwen/projects/*/chats` e `~/.qwen/tmp/*/chats`, com suporte a `QWEN_HOME` |

## Contribuir e publicar

`./scripts/test.sh` valida os coletores com dados sintéticos. O GitHub Actions executa esses testes e empacota uma versão universal de teste. Para propor uma nova fonte, inclua um exemplo sintético do formato, a unidade dos contadores e a origem do timestamp.

`./scripts/package.sh` gera o ZIP local e o checksum SHA-256 em `dist/`. Para distribuir um binário assinado e notarizado, configure a identidade **Developer ID Application** e um [perfil do `notarytool`](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) no Chaveiro antes de empacotar.

```sh
SIGNING_IDENTITY='Developer ID Application: …' NOTARY_PROFILE='…' ./scripts/package.sh
```

Crie a tag do mesmo número de versão do `Info.plist` e anexe o ZIP notarizado e seu checksum à release. O código-fonte também pode ser distribuído por tag e compilado localmente.

Licença [MIT](LICENSE).
