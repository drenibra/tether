import AppKit
import Combine
import TetherCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let paths = TetherPaths()
    private var store: BoardStore!
    private var panel: OverlayPanel!
    private var watcher: SpoolWatcher!
    private var statusItem: NSStatusItem!
    private var subscriptions: Set<AnyCancellable> = []
    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One overlay is enough: a second launch just steps aside.
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            NSApp.terminate(nil)
            return
        }

        try? paths.ensure()
        store = BoardStore(paths: paths)
        store.requestConnect = { [weak self] in self?.connect() }
        store.onEffect = { [weak self] effect in self?.handle(effect) }

        panel = OverlayPanel(store: store)
        store.releaseKeyboard = { [weak self] in self?.panel.releaseKeyboard() }
        if !defaults.bool(forKey: "hidden") { panel.show() }

        watcher = SpoolWatcher(paths: paths) { [weak self] events in self?.store.ingest(events) }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(openRequested(_:)), name: AppDelegate.openRequest, object: nil)
        setUpStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.saveNow()
    }

    static let openRequest = Notification.Name("app.tether.overlay.open")

    @objc private func openRequested(_ note: Notification) {
        guard let sessionID = note.object as? String else { return }
        // Give the folder watcher a beat so the task reflects the session's latest event.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.store.open(sessionID: sessionID)
        }
    }

    private func handle(_ effect: BoardEffect) {
        if case .needsInput = effect, defaults.bool(forKey: "soundOnNeedsInput") {
            NSSound(named: "Glass")?.play()
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        // The menu bar icon turns into a raised hand while anything is waiting on the user,
        // so it is visible even with the overlay hidden.
        store.$board
            .map { board in board.tasks.contains { $0.isOpen && $0.status == .needsInput } }
            .removeDuplicates()
            .sink { [weak self] waiting in
                let symbol = waiting ? "hand.raised.fill" : "checklist"
                self?.statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Tether")
            }
            .store(in: &subscriptions)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.refreshHooksInstalled()
        menu.removeAllItems()
        menu.addItem(item(panel.isVisible ? "Hide Tether" : "Show Tether", #selector(toggleVisible)))
        menu.addItem(.separator())
        menu.addItem(item("Add new Claude sessions automatically", #selector(toggleAutoLink), on: store.board.autoLink))
        menu.addItem(item("Play a sound when Claude needs you", #selector(toggleSound), on: defaults.bool(forKey: "soundOnNeedsInput")))
        menu.addItem(item("Stay put when switching desktops", #selector(togglePin), on: OverlayPanel.pinsToScreen))
        menu.addItem(.separator())
        if store.hooksInstalled {
            menu.addItem(item("Disconnect from Claude Code", #selector(disconnect)))
        } else {
            menu.addItem(item("Connect to Claude Code…", #selector(connect)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit Tether", #selector(quit)))
    }

    private func item(_ title: String, _ action: Selector, on: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func toggleVisible() {
        if panel.isVisible {
            panel.orderOut(nil)
            defaults.set(true, forKey: "hidden")
        } else {
            panel.show()
            defaults.set(false, forKey: "hidden")
        }
    }

    @objc private func toggleAutoLink() {
        store.setAutoLink(!store.board.autoLink)
    }

    /// The pin moves the window out of the desktops for good, so switching it means a fresh window.
    @objc private func togglePin() {
        OverlayPanel.pinsToScreen.toggle()
        let wasVisible = panel.isVisible
        panel.close()
        panel = OverlayPanel(store: store)
        if wasVisible { panel.show() }
    }

    @objc private func toggleSound() {
        defaults.set(!defaults.bool(forKey: "soundOnNeedsInput"), forKey: "soundOnNeedsInput")
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Claude Code connection

    @objc private func connect() {
        let alert = NSAlert()
        alert.messageText = "Connect Tether to Claude Code?"
        alert.informativeText = """
        Tether adds a hook to ~/.claude/settings.json so each session reports when it starts, \
        finishes, or needs you. The hook only writes those events to ~/.tether on this Mac.

        Your settings are backed up to ~/.tether/backups first. Sessions you start after this \
        show up on their own; ones already open may need a restart.
        """
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run("Tether couldn't connect") { try store.connect() }
    }

    @objc private func disconnect() {
        run("Tether couldn't disconnect") { try store.disconnect() }
    }

    private func run(_ failure: String, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failure
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
