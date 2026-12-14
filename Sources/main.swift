import AppKit
import CoreGraphics
import Darwin
import ServiceManagement
import SwiftUI

@MainActor
final class MenuBarApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = DashboardModel()
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var item: NSStatusItem!
    private var pointerTimer: Timer?
    private var refreshTimer: Timer?
    private var outsideSince: TimeInterval?
    private var hoverSince: TimeInterval?
    private var suppressHover = false
    private var inStatusMenu = false
    private var globalClick: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: l10n("Monitor de Tokens"))
            image?.isTemplate = true
            button.image = image
            button.setAccessibilityLabel(l10n("Monitor de Tokens"))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self
            button.action = #selector(statusClicked)
        }

        let dashboard = NSHostingController(rootView: Dashboard(model: model, openSettings: { [weak self] in
            self?.openSettings()
        }) { [weak self] size in
            DispatchQueue.main.async { [weak self] in
                guard let self, size.width > 0, size.height > 0,
                      abs(self.popover.contentSize.height - size.height) > 1 else { return }
                self.popover.contentSize = size
            }
        })
        popover.contentViewController = dashboard
        popover.contentSize = dashboard.sizeThatFits(in: NSSize(width: 333, height: 560))
        popover.behavior = .applicationDefined
        popover.delegate = self
        model.refresh()
        model.refreshQuotas()

        // Status items live in a system-owned menu bar. Sampling the cursor works
        // without Accessibility permissions while another application is active.
        pointerTimer = Timer(timeInterval: 0.12, target: self, selector: #selector(checkPointer),
                             userInfo: nil, repeats: true)
        pointerTimer?.tolerance = 0.025
        if let pointerTimer { RunLoop.main.add(pointerTimer, forMode: .common) }
        refreshTimer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(refresh),
                                           userInfo: nil, repeats: true)
        refreshTimer?.tolerance = 3
        globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pointerTimer?.invalidate()
        refreshTimer?.invalidate()
        if let globalClick { NSEvent.removeMonitor(globalClick) }
    }

    private var statusFrame: NSRect? {
        guard let button = item.button, let window = button.window, window.isVisible, item.isVisible else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private var popoverFrame: NSRect? {
        popover.contentViewController?.view.window?.frame.insetBy(dx: -3, dy: -6)
    }

    @objc private func checkPointer() {
        guard !inStatusMenu else { return }
        let cursor = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let overStatus = statusFrame?.contains(cursor) == true
        if !overStatus {
            hoverSince = nil
            suppressHover = false
        }
        if popover.isShown {
            guard !model.pinned else { return }
            if overStatus || popoverFrame?.contains(cursor) == true {
                outsideSince = nil
            } else if let outsideSince, now - outsideSince > 0.22 {
                closePopover(suppress: false)
            } else if outsideSince == nil {
                outsideSince = now
            }
        } else if overStatus && !suppressHover && NSEvent.pressedMouseButtons == 0 {
            if let hoverSince, now - hoverSince > 0.3 {
                showPopover(pinned: false)
            } else if hoverSince == nil {
                hoverSince = now
            }
        }
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else if popover.isShown && model.pinned {
            closePopover(suppress: true)
        } else {
            showPopover(pinned: true)
        }
    }

    private func showPopover(pinned: Bool) {
        guard let button = item.button else { return }
        model.pinned = pinned
        outsideSince = nil
        guard !popover.isShown else { return }
        if let height = button.window?.screen?.visibleFrame.height {
            model.localListHeightLimit = min(530, max(225, height - 145))
        }
        if let last = model.snapshot?.updated, Date().timeIntervalSince(last) > 30 { model.refresh() }
        model.refreshQuotas()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func closePopover(suppress: Bool) {
        suppressHover = suppress
        hoverSince = nil
        outsideSince = nil
        popover.close()
    }

    private func clickedOutside() {
        guard popover.isShown, model.pinned else { return }
        let cursor = NSEvent.mouseLocation
        if statusFrame?.contains(cursor) != true && popoverFrame?.contains(cursor) != true {
            closePopover(suppress: false)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        model.pinned = false
    }

    @objc private func refresh() {
        model.refresh()
        if popover.isShown { model.refreshQuotas() }
    }

    @objc private func refreshNow() { model.refresh(force: true) }

    private func showStatusMenu() {
        guard let button = item.button else { return }
        closePopover(suppress: true)
        let menu = NSMenu()

        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let entry = menu.addItem(withTitle: l10n(title), action: action, keyEquivalent: "")
            entry.target = self
            return entry
        }

        _ = add("Abrir painel", #selector(openPinned))
        _ = add("Atualizar agora", #selector(refreshNow))
        _ = add("Ajustes", #selector(openSettings))
        menu.addItem(.separator())
        _ = add("Uso da conta Codex ↗", #selector(openCodexUsage))
        _ = add("Cotas do Antigravity ↗", #selector(openAntigravityUsage))
        menu.addItem(.separator())
        let loginStatus = SMAppService.mainApp.status
        let login = add("Abrir ao iniciar sessão", #selector(toggleLogin))
        login.state = loginStatus == .enabled ? .on : (loginStatus == .requiresApproval ? .mixed : .off)
        _ = add("Encerrar Monitor de Tokens", #selector(quit))

        inStatusMenu = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 3), in: button)
        inStatusMenu = false
    }

    @objc private func openSettings() {
        closePopover(suppress: true)
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 450, height: 510),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = l10n("Ajustes")
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model) { [weak self] in
                self?.settingsWindow?.close()
            })
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openPinned() { showPopover(pinned: true) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openCodexUsage() {
        NSWorkspace.shared.open(URL(string: "https://chatgpt.com/codex/settings/usage")!)
    }

    @objc private func openAntigravityUsage() {
        NSWorkspace.shared.open(URL(string: "https://antigravity.google/docs/cli/commands/usage")!)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = l10n("Não foi possível alterar a abertura automática")
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

if CommandLine.arguments.contains("--claude-statusline") {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    if let line = try? ClaudeQuota.capture(input) { print(line) }
} else if CommandLine.arguments.contains("--snapshot") {
    let data = try JSONEncoder().encode(UsageReader().snapshot(preferences: ProviderPreferences.load()))
    FileHandle.standardOutput.write(data + Data([10]))
} else if CommandLine.arguments.contains("--quotas") {
    struct Probe: Encodable {
        var report: QuotaReport?
        var error: QuotaError?
    }
    let probes = QuotaProvider.allCases.map { provider -> (String, Probe) in
        do {
            return (provider.rawValue, Probe(report: try QuotaClient.fetch(provider)))
        } catch {
            return (provider.rawValue, Probe(error: error as? QuotaError ?? .invalidResponse))
        }
    }
    let data = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: probes))
    FileHandle.standardOutput.write(data + Data([10]))
} else if CGSessionCopyCurrentDictionary() == nil {
    let message = l10n("Abra o Monitor de Tokens pelo Finder em uma sessão gráfica do macOS.")
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(EXIT_FAILURE)
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = MenuBarApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
