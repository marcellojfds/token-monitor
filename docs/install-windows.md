# Install Token Monitor on Windows

Requires Windows 11 on x64 or ARM64. The app appears near the clock in the taskbar's notification area. Windows may put the icon in the hidden-icon menu.

## Install a release package

1. Open [Releases](https://github.com/marcellojfds/token-monitor/releases) and download the Windows ZIP for your architecture when one is available. Check **Settings → System → About → System type** to identify your architecture.
2. To check the archive, run `Get-FileHash .\Token-Monitor-1.6.0-windows-x64.zip -Algorithm SHA256` in PowerShell and compare it with the accompanying checksum. Use the actual archive name if you downloaded a different architecture or version.
3. Extract the entire ZIP to a folder you can keep, such as `%LOCALAPPDATA%\Programs\TokenMonitor`. Run `TokenMonitor.exe` from that folder. A self-contained release includes its .NET runtime.
4. Click the tray icon to open the **Limits** and **Local tokens** panel. Use **Esc** to close it. Right-click the tray icon to open Settings, refresh, or quit.

A development package may be unsigned. If Windows blocks an archive or executable, confirm its source and check the warning. You can also build the app locally using the steps below.

## Build from source

Install [Git for Windows](https://git-scm.com/install/windows) and the [.NET 10 SDK for Windows](https://dotnet.microsoft.com/download/dotnet/10.0). In PowerShell, choose either `win-x64` or `win-arm64` for `$rid`.

```powershell
git clone https://github.com/marcellojfds/token-monitor.git
Set-Location token-monitor
$rid = 'win-x64'
$folder = Join-Path $env:LOCALAPPDATA 'Programs\TokenMonitor'
dotnet publish Windows/Monitor.Windows/Monitor.Windows.csproj -c Release -r $rid --self-contained true -o $folder
```

After the build succeeds, run `TokenMonitor.exe` in that folder or use `& (Join-Path $folder 'TokenMonitor.exe')`. To create a portable ZIP and checksum in `dist/`, run `pwsh -File ./Windows/package.ps1 -Runtime win-x64` from the repository root. Use `win-arm64` for ARM64.

## Set up your providers

Open **Settings** from the tray menu and check the session readers you use. The monitor saves these selections and starts reading immediately. Providers such as Claude Code appear at the top of the main panel with today’s usage. Click a provider card for the last 12 hours or open **Local tokens** for the seven-day view. If Claude Code has no local records yet, start a session on this PC and send a prompt. Use **Save** to apply changes to manual providers.

For live account quotas, sign in to the native Windows Codex and Antigravity CLIs first. Antigravity needs `agy` version 1.1.11 or later.

The app searches your `PATH` and known native installation folders. If needed, set the user environment variable `CODEX_EXE` or `AGY_EXE` to the full path of the executable and restart Token Monitor. Native Windows logs are tracked under the Windows user profile by default. Sessions in a WSL distribution require pointing the reader at the corresponding local log folder using the documented overrides. Live quota checks use native Windows executables.

Use **Launch at sign-in** in the tray menu to start the app with your Windows session.


## Claude Code account quotas

Enable **Claude Code** in **Settings** and choose **Connect Claude Code quotas**. Start a new native Claude Code session and send a message. Open Token Monitor to see the remaining percentage and next reset for **5 hours** and **Week**, in both **Limits** and **Local tokens**.

These readings come from the [Claude Code status line](https://code.claude.com/docs/en/statusline) after a response on a supported Claude subscription. A window can be unavailable on some plans, before the first response, or after it expires. The monitor shows the time of the last reading and never estimates account quota from local token totals.

The setup adds a status line to your Claude Code user settings when there is none. If you use a custom status line, feed the same stdin JSON to your status script and to the monitor's capture command. Preserve the output of your existing script. The monitor writes only the two validated quota windows to `%USERPROFILE%\.claude\token-monitor-quota.json` on Windows. Both the capture and the monitor respect the `CLAUDE_CONFIG_DIR` environment variable.

For an existing PowerShell status script, send the payload to both commands. Adjust the paths to your extracted app and your custom status script.

```powershell
$payload = [Console]::In.ReadToEnd()
$payload | & 'C:/Apps/Token Monitor/TokenMonitor.exe' --claude-statusline | Out-Null
$payload | & "$HOME/.claude/statusline-original.ps1"
```

## Update or remove

Quit the running app from its tray menu. Extract the updated release to the same folder or rerun the source build after `git pull --ff-only`. To remove the app, turn off **Launch at sign-in**, quit, and delete the folder. Settings are stored under `%LOCALAPPDATA%\TokenMonitor`.

## Troubleshooting

- If the icon is missing, open the hidden-icon menu next to the clock.
- If quotas are missing, check that `codex.exe` or `agy.exe` is installed and that you are already signed in. Account plans can expose different windows.
- If a provider shows no tokens, check the selected period and confirm the CLI has written usage records to its session directory.
- If a package fails immediately, check that the download matches your processor type. For a source build, check the installed SDK with `dotnet --list-sdks`.
