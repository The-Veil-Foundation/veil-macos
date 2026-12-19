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

    func setConnected(_ connected: Bool, degraded: Bool = false) {
        let symbol: String
        if degraded {
            symbol = "exclamationmark.shield"
        } else if connected {
            symbol = "shield.lefthalf.filled"
        } else {
            symbol = "shield.slash"
        }
        statusItem?.button?.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: degraded ? "Veil (Warning)" : "Veil"
        )
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let store, let connection, let loc else { return }
        menu.removeAllItems()

        if let restoreError = connection.proxyRestoreError {
            menu.addItem(MenuBarActionItem(loc("Restore settings")) {
                connection.retryRestoreProxySettings()
            })
            let warn = NSMenuItem(title: loc("System proxy settings need attention"),
                                  action: nil, keyEquivalent: "")
            warn.toolTip = restoreError
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        if connection.isConnected || connection.state == .connecting {
            menu.addItem(MenuBarActionItem(loc("Disconnect")) { connection.disconnect() })
            let status: String
            if connection.degradedReason != nil {
                status = loc("Proxy unavailable · Traffic may bypass Veil")
            } else if connection.isConnected {
                status = connection.activeServerName
            } else {
                status = loc("Connecting…")
            }
            menu.addItem(NSMenuItem(title: status, action: nil, keyEquivalent: ""))
        } else if let selected = store.server(withID: store.selectedServerID) {
            menu.addItem(MenuBarActionItem(loc("Connect")) { connection.connect(to: selected) })
            menu.addItem(NSMenuItem(title: selected.name, action: nil, keyEquivalent: ""))
        } else {
            menu.addItem(NSMenuItem(title: loc("Select a server"), action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())

        let subscriptions = store.subscriptions.filter { !$0.servers.isEmpty }
        for subscription in subscriptions {
            let item = NSMenuItem(title: subscription.name, action: nil, keyEquivalent: "")
            item.submenu = ServerSubmenu(
                title: subscription.name,
                provider: { [weak self] in
                    self?.store?.subscriptions
                        .first { $0.id == subscription.id }?.servers ?? []
                },
                connection: connection,
                choose: { [weak self] server in
                    self?.store?.select(server.id)
                    connection.connect(to: server)
                })
            menu.addItem(item)
        }

        if !subscriptions.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(MenuBarActionItem(loc("Open Window")) { [weak self] in
            DockIcon.setHidden(store.settings.hideDockIcon)
            self?.openWindow?()
            DispatchQueue.main.async { DockIcon.activate() }
        })
        menu.addItem(MenuBarActionItem(loc("Quit Veil"), keyEquivalent: "q") {
            connection.disconnect()
            NSApp.terminate(nil)
        })
    }
}

/// An item that runs a closure. File-scoped rather than nested so the lazily
/// built server submenu can create the same kind of item.
@MainActor
private final class MenuBarActionItem: NSMenuItem {
    private let perform: () -> Void

    init(_ title: String, keyEquivalent: String = "", perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("MenuBarActionItem is created in code")
    }

    @objc private func invoke() {
        perform()
    }
}

/// A subscription's submenu, filled when it is first opened rather than when
/// the status menu is built. A provider can sell thousands of nodes; building
/// an `NSMenuItem` for every one of them made opening the status menu allocate
/// the whole list on the main thread.
///
/// The item states are refreshed on each open, so the check mark follows the
/// active server without rebuilding the menu.
@MainActor
private final class ServerSubmenu: NSMenu, NSMenuDelegate {
    private let provider: () -> [ProxyConfig]
    private let connection: ConnectionManager
    private let choose: (ProxyConfig) -> Void
    private var builtIDs: [UUID] = []

    init(title: String,
         provider: @escaping () -> [ProxyConfig],
         connection: ConnectionManager,
         choose: @escaping (ProxyConfig) -> Void) {
        self.provider = provider
        self.connection = connection
        self.choose = choose
        super.init(title: title)
        delegate = self
    }

    required init(coder: NSCoder) {
        fatalError("ServerSubmenu is created in code")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let servers = provider()
        let ids = servers.map(\.id)
        if ids != builtIDs {
            removeAllItems()
            for server in servers {
                let item = MenuBarActionItem(server.name) { [choose] in choose(server) }
                addItem(item)
            }
            builtIDs = ids
        }
        for (item, server) in zip(items, servers) {
            item.state = connection.activeServerID == server.id ? .on : .off
        }
    }
}
