# Token Monitor

Track AI coding usage from the macOS menu bar or the Windows taskbar's notification area. Open a provider card to see its last 12 hours of local activity. For Codex, Gemini in Antigravity, and Claude Code, the app also shows remaining quota and reset times when the CLI exposes them.

| Platform | Requirements | Installation |
| --- | --- | --- |
| macOS | macOS 14 Sonoma or later, Apple Silicon or Intel | [macOS installation guide](docs/install-macos.md) |
| Windows | Windows 11, x64 or ARM64 | [Windows installation guide](docs/install-windows.md) |

## Providers

| Provider | Local usage | Account quotas |
| --- | --- | --- |
| OpenAI Codex | Session token history | Five-hour and weekly windows when available |
| Gemini in Antigravity (AGY) | Session token history | Five-hour and weekly windows when available |
| Claude Code | Session token history, enabled in Settings | Five-hour and weekly windows via the CLI (local readings as fallback) |
| Kimi Code, Grok Build, OpenCode, Qwen Code | Session token history, enabled in Settings | — |
| Any other provider | Manual usage entries in Settings | — |

Local usage covers today and the previous six calendar days. Expand a card for the last 12 hours and the recorded input, cache, and output counts. The app uses the CLI sessions already on the computer. Preferences and manual readings stay local. No Token Monitor account or telemetry service is required.

## Local data sources

The reader extracts timestamps, usage counters, and identifiers used to avoid double counting. OpenCode's database is opened in read-only mode. Account quota checks run through the installed Codex, Antigravity, and Claude Code CLIs, keeping Claude Code’s saved plan usage and status line cache as automatic fallback when the CLI is unavailable or older. Live readings remain available with the terminal closed.

| Provider | Default history under your user profile | Path override |
| --- | --- | --- |
| Codex | `.codex/sessions`, `.codex/archived_sessions` | `CODEX_HOME` |
| Antigravity | `.gemini/antigravity/brain`, `.gemini/antigravity-cli/brain` | — |
| Claude Code | `.claude/projects` | `CLAUDE_CONFIG_DIR` |
| Kimi Code | `.kimi-code/sessions` | `KIMI_CODE_HOME` |
| Grok Build | `.grok/sessions` | `GROK_HOME` |
| OpenCode | `.local/share/opencode/opencode.db`. Windows also checks `%LOCALAPPDATA%\opencode\opencode.db`. | `XDG_DATA_HOME`, `OPENCODE_DB` |
| Qwen Code | `.qwen/projects/*/chats`, `.qwen/tmp/*/chats` | `QWEN_HOME` |

Grok Build requires completed-turn counters in `updates.jsonl`. macOS uses an installed `zstd` command to read compressed Codex archives. Windows includes decompression. The two apps use English or Brazilian Portuguese based on system preferences.

## Development

The macOS app is built with AppKit, SwiftUI, and Swift Charts. The Windows app uses .NET 10 and Windows Forms. Use synthetic usage events when contributing a collector or reproducing an issue.

- macOS fixture tests from the repository root with `./scripts/test.sh`.
- Windows fixture tests with `dotnet run --project Windows/Monitor.Tests/Monitor.Tests.csproj -c Release`.
- macOS universal ZIP and SHA-256 checksum with `./scripts/package.sh`. Distribution signing and notarization are described in the [macOS guide](docs/install-macos.md#release-packaging).
- Windows x64 and ARM64 ZIPs, checksums, and PowerShell diagnostics in the [Windows guide](docs/install-windows.md#build-from-source).

Code licensed under [MIT](LICENSE).
