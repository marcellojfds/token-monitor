# Install Token Monitor on macOS

Requires macOS 14 Sonoma or later on an Apple Silicon or Intel Mac.

## Build from GitHub

1. Open the **Terminal** app from Applications → Utilities on your Mac.
2. If the Xcode Command Line Tools are missing, run `xcode-select --install` and finish the installer.
3. Clone and build the app.

```sh
git clone https://github.com/marcellojfds/token-monitor.git
cd token-monitor
./build.sh "$HOME/Applications/Monitor de Tokens.app"
open "$HOME/Applications"
```

4. In Finder, open **Monitor de Tokens.app**. Look for the chart icon in the menu bar.

## Install a release package

Open [Releases](https://github.com/marcellojfds/token-monitor/releases) for available builds. If a notarized macOS ZIP is available, extract it, move the app to Applications, and open it in Finder. An archive ending in `universal-teste.zip` is an ad hoc test build. Use the source instructions above for a locally compiled copy.

## Set up your providers

Open the gear button and enable the providers you use. The monitor starts reading local sessions immediately. Providers such as Claude Code appear at the top of the main panel with today’s usage. Click a provider card for the last 12 hours or open **Local tokens** to see all enabled providers and the seven-day view. If Claude Code has no local records yet, start a session on this Mac and send a prompt.

For live quotas, install and sign in to the native Codex CLI, the Antigravity CLI, or Claude Code. Antigravity needs `agy` version 1.1.11 or later. The app looks for executables in `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin`, and `PATH`.

To start with your Mac, open the icon menu and choose **Launch at Login**. macOS may ask you to enable it in **System Settings → General → Login Items & Extensions**.


## Claude Code account quotas

Enable **Claude Code** in **Settings**. Token Monitor queries live five-hour and weekly account quotas directly through the installed, signed-in `claude` CLI using its zero-token headless control protocol, so readings stay current even with the terminal closed.

If the installed CLI is older or unavailable, Token Monitor automatically falls back to account quota readings saved locally by Claude Code (`~/.claude.json`) or its [status line](https://code.claude.com/docs/en/statusline) cache. You can optionally choose **Connect Claude Code quotas** to enable status line updates as well.

Both **Limits** and **Local tokens** show the five-hour and weekly windows when your plan provides them. Fallback readings over an hour old or past their reset are labeled as previous readings.

The setup adds a status line to your Claude Code user settings when there is none. If you use a custom status line, feed the same stdin JSON to your status script and to the monitor's capture command. Preserve the output of your existing script. The monitor writes only the two validated quota windows to `~/.claude/token-monitor-quota.json` on macOS. Both the capture and the monitor respect the `CLAUDE_CONFIG_DIR` environment variable.

For an existing shell script, capture the status payload once and pass it to both commands. Adjust the app path to match where you installed it.

```sh
payload=$(cat)
printf '%s' "$payload" | "$HOME/Applications/Monitor de Tokens.app/Contents/MacOS/MonitorDeTokens" --claude-statusline >/dev/null
printf '%s' "$payload" | "$HOME/.claude/statusline-original.sh"
```

## Update or remove

Quit the app from its menu. In your clone, run `git pull --ff-only` and repeat the build command to update the installed copy. To remove it, turn off **Launch at Login**, quit, and move the app bundle to the Trash.

## Troubleshooting

- For a `SwiftUIMacros` error, choose a compatible Xcode toolchain and SDK. If your working Xcode lives in `/Applications/Xcode.app`, run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build.sh "$HOME/Applications/Monitor de Tokens.app"`. The build also accepts `SDKROOT` pointing to an installed macOS SDK.
- Open the app from Finder on your logged-in desktop. A headless agent may have permission to build while lacking access to the GUI.
- If signature verification reports Finder metadata or a resource fork, rerun the build to replace the affected app bundle. Check it with `codesign --verify --deep --strict "$HOME/Applications/Monitor de Tokens.app"`.
- If macOS shows a security alert, record the exact message and confirm you are using the intended build.

## Release packaging

`./scripts/package.sh` writes a universal ZIP with both architectures and a SHA-256 checksum to `dist/`. To distribute a notarized archive, use an installed Developer ID Application identity and a [notarytool Keychain profile](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

```sh
SIGNING_IDENTITY='Developer ID Application: …' NOTARY_PROFILE='…' ./scripts/package.sh
```
