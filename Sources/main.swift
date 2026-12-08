import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let orch = Orchestrator.shared
    private let cfg = Config.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        orch.onChange = { [weak self] in self?.refreshButton() }
        LocationAuth.shared.onChange = { [weak self] in self?.refreshButton() }
        LocationAuth.shared.request()
        orch.start()
        refreshButton()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { Diagnostics.dump() }

        // First run: open the menu automatically so the icon points at itself.
        if !cfg.isConfigured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.statusItem.button?.performClick(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        orch.shutdown()
    }

    // MARK: - Status item

    private func refreshButton() {
        guard let button = statusItem.button else { return }
        let symbol: String
        let title: String

        // Always carry a text label: an icon-only item is easy to lose in a
        // crowded menu bar, and invisible entirely if it lands behind the notch.
        switch orch.state {
        case .unconfigured:
            symbol = "printer.dotmatrix"
            title = " Set up"
        case .idle(let pending):
            symbol = pending > 0 ? "printer.fill" : "printer"
            title = pending > 0 ? " \(pending) waiting" : " Print"
        case .working:
            symbol = "arrow.triangle.2.circlepath"
            title = " working…"
        case .failed:
            symbol = "exclamationmark.triangle.fill"
            title = " failed"
        }

        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Print Downstairs")
        button.image?.isTemplate = true
        button.title = title
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Current state
        let statusText: String
        switch orch.state {
        case .unconfigured:    statusText = "Choose your networks and printer below"
        case .idle(let n):     statusText = n == 0 ? "Nothing waiting" : "\(n) job(s) held, ready to print"
        case .working(let s):  statusText = s
        case .failed(let s):   statusText = "⚠︎ \(s)"
        }
        menu.addItem(disabled(statusText))
        menu.addItem(.separator())

        // Primary action
        let pending: Int = { if case .idle(let n) = orch.state { return n }; return 0 }()
        let printItem = NSMenuItem(title: pending > 0 ? "Print \(pending) waiting job(s) now" : "Print now",
                                   action: #selector(printNow), keyEquivalent: "p")
        printItem.target = self
        printItem.isEnabled = cfg.isConfigured
        menu.addItem(printItem)

        let auto = NSMenuItem(title: "Print automatically when a job appears",
                              action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = cfg.autoPrint ? .on : .off
        menu.addItem(auto)

        menu.addItem(.separator())

        // Settings
        menu.addItem(submenu("Home network", options: WiFi.preferredNetworks(),
                             selected: cfg.homeSSID, action: #selector(pickHome(_:))))
        menu.addItem(submenu("Shop network", options: WiFi.preferredNetworks(),
                             selected: cfg.shopSSID, action: #selector(pickShop(_:))))
        menu.addItem(submenu("Printer", options: PrintQueue.availableQueues(),
                             selected: cfg.printerQueue, action: #selector(pickPrinter(_:))))

        // Both are needed: CoreWLAN requires a password to associate, including
        // for the network we are coming back to.
        for (label, ssid) in [("shop", cfg.shopSSID), ("home", cfg.homeSSID)] {
            let stored = KeychainStore.password(for: ssid) != nil
            let item = NSMenuItem(title: "Set \(label) Wi-Fi password\(stored ? " ✓" : "…")",
                                  action: #selector(setPassword(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ssid
            item.isEnabled = !ssid.isEmpty
            menu.addItem(item)
        }

        menu.addItem(.separator())

        // macOS blocks all Wi-Fi switching without this, so make its state visible.
        let loc = LocationAuth.shared
        let locItem = NSMenuItem(title: "Location access: \(loc.statusText)",
                                 action: loc.isAuthorized ? nil : #selector(fixLocation),
                                 keyEquivalent: "")
        locItem.target = self
        locItem.isEnabled = !loc.isAuthorized
        menu.addItem(locItem)

        menu.addItem(disabled("Last run: \(orch.lastSummary)"))

        let diagItem = NSMenuItem(title: "Run diagnostics", action: #selector(runDiagnostics), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        let logItem = NSMenuItem(title: "Open timing log", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func submenu(_ title: String, options: [String], selected: String,
                         action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: "\(title): \(selected.isEmpty ? "—" : selected)",
                                action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if options.isEmpty {
            sub.addItem(disabled("None found"))
        }
        for option in options {
            let item = NSMenuItem(title: option, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = option
            item.state = (option == selected) ? .on : .off
            sub.addItem(item)
        }
        parent.submenu = sub
        return parent
    }

    // MARK: - Actions

    @objc private func printNow() { orch.printNow() }

    @objc private func toggleAuto() { cfg.autoPrint.toggle() }

    @objc private func pickHome(_ sender: NSMenuItem) {
        cfg.homeSSID = sender.representedObject as? String ?? ""
        cfg.homeGatewayMAC = ""   // re-learn on next cycle
    }

    @objc private func pickShop(_ sender: NSMenuItem) {
        cfg.shopSSID = sender.representedObject as? String ?? ""
        cfg.shopGatewayMAC = ""
    }

    @objc private func pickPrinter(_ sender: NSMenuItem) {
        cfg.printerQueue = sender.representedObject as? String ?? ""
        PrintQueue.ensureRetryPolicy(cfg.printerQueue)
    }

    @objc private func setPassword(_ sender: NSMenuItem) {
        guard let ssid = sender.representedObject as? String, !ssid.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Password for “\(ssid)”"
        alert.informativeText = "Required even though macOS has this network saved: CoreWLAN cannot reuse the system credential."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            let value = field.stringValue
            if value.isEmpty {
                KeychainStore.clearPassword(for: ssid)
            } else {
                KeychainStore.setPassword(value, for: ssid)
            }
        }
    }

    @objc private func openLog() {
        if !FileManager.default.fileExists(atPath: orch.logURL.path) {
            orch.log("(log created)")
        }
        NSWorkspace.shared.open(orch.logURL)
    }

    @objc private func runDiagnostics() {
        DispatchQueue.global().async { Diagnostics.dump() }
    }

    @objc private func fixLocation() {
        LocationAuth.shared.request()
        LocationAuth.shared.openSettings()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
