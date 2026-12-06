import AppKit

/// Builds the current controls when the user opens the status menu.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var store: ServerStore?
    private weak var connection: ConnectionManager?
    private var loc: Loc?
    private var openWindow: (() -> Void)?

    func configure(store: ServerStore, connection: ConnectionManager, loc: Loc,
                   openWindow: @escaping () -> Void) {
        self.store = store
        self.connection = connection
        self.loc = loc
        self.openWindow = openWindow

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        setVisible(store.settings.showMenuBarIcon)
        setConnected(connection.isConnected)
    }

    func setVisible(_ visible: Bool) {
        statusItem?.isVisible = visible
    }

    func setConnected(_ connected: Bool) {
        statusItem?.button?.image = NSImage(
            systemSymbolName: connected ? "shield.lefthalf.filled" : "shield.slash",
            accessibilityDescription: "Veil"
        )
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let store, let connection, let loc else { return }
        menu.removeAllItems()

        if connection.isConnected || connection.state == .connecting {
            menu.addItem(ActionItem(loc("Disconnect")) { connection.disconnect() })
            let status = connection.isConnected ? connection.activeServerName : loc("Connecting…")
            menu.addItem(NSMenuItem(title: status, action: nil, keyEquivalent: ""))
        } else if let selected = store.server(withID: store.selectedServerID) {
            menu.addItem(ActionItem(loc("Connect")) { connection.connect(to: selected) })
            menu.addItem(NSMenuItem(title: selected.name, action: nil, keyEquivalent: ""))
        } else {
            menu.addItem(NSMenuItem(title: loc("Select a server"), action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())

        let subscriptions = store.subscriptions.filter { !$0.servers.isEmpty }
        for subscription in subscriptions {
            let item = NSMenuItem(title: subscription.name, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: subscription.name)
            for server in subscription.servers {
                let action = ActionItem(server.name) {
                    store.select(server.id)
                    connection.connect(to: server)
                }
                action.state = connection.activeServerID == server.id ? .on : .off
                submenu.addItem(action)
            }
            item.submenu = submenu
            menu.addItem(item)
        }

        if !subscriptions.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem(loc("Open Window")) { [weak self] in
            DockIcon.setHidden(store.settings.hideDockIcon)
            self?.openWindow?()
            DispatchQueue.main.async { DockIcon.activate() }
        })
        menu.addItem(ActionItem(loc("Quit Veil"), keyEquivalent: "q") {
            connection.disconnect()
            NSApp.terminate(nil)
        })
    }

    private final class ActionItem: NSMenuItem {
        private let perform: () -> Void

        init(_ title: String, keyEquivalent: String = "", perform: @escaping () -> Void) {
            self.perform = perform
            super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
            target = self
        }

        required init(coder: NSCoder) {
            fatalError("ActionItem is created in code")
        }

        @objc private func invoke() {
            perform()
        }
    }
}
