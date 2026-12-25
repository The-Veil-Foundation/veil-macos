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
        populate(menu, store: store, connection: connection, loc: loc)
    }

    func populate(_ menu: NSMenu,
                  store: ServerStore,
                  connection: ConnectionManager,
                  loc: Loc) {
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

        let choose: (ProxyConfig) -> Void = { [weak store, weak connection] fallback in
            let current = store?.server(withID: fallback.id) ?? fallback
            store?.select(current.id)
            connection?.connect(to: current)
        }

        let ownGroups = store.settings.serverGroups.compactMap { store.representative(for: $0) }
        if !ownGroups.isEmpty {
            let title = loc("Groups")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = ServerSubmenu(
                title: title,
                servers: { [weak store] in
                    guard let store else { return [] }
                    return store.settings.serverGroups.compactMap { store.representative(for: $0) }
                },
                connection: connection,
                choose: choose)
            menu.addItem(item)
        }

        let subscriptions = store.orderedSubscriptions.filter { sub in
            !sub.servers.isEmpty || sub.declaredGroups.contains { store.representative(for: $0) != nil }
        }
        for subscription in subscriptions {
            let item = NSMenuItem(title: subscription.name, action: nil, keyEquivalent: "")
            item.submenu = ServerSubmenu(
                title: subscription.name,
                groups: { [weak store] in
                    guard let store,
                          let sub = store.subscriptions.first(where: { $0.id == subscription.id })
                    else { return [] }
                    return sub.declaredGroups.compactMap { store.representative(for: $0) }
                },
                servers: { [weak store] in
                    store?.subscriptions
                        .first { $0.id == subscription.id }?.servers ?? []
                },
                connection: connection,
                choose: choose)
            menu.addItem(item)
        }

        if !ownGroups.isEmpty || !subscriptions.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(MenuBarActionItem(loc("Open Window")) { [weak self, weak store] in
            if let store {
                DockIcon.setHidden(store.settings.hideDockIcon)
            }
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

/// A source's submenu, filled when it is first opened rather than when the
/// status menu is built. A provider can sell thousands of nodes; building an
/// `NSMenuItem` for every one of them made opening the status menu allocate
/// the whole list on the main thread.
///
/// The item states are refreshed on each open, so the check mark follows the
/// active server or group without rebuilding the menu.
@MainActor
private final class ServerSubmenu: NSMenu, NSMenuDelegate {
    private struct Snapshot: Equatable {
        struct Entry: Equatable {
            let id: UUID
            let name: String
        }
        let groups: [Entry]
        let servers: [Entry]
    }

    private let groupsProvider: () -> [ProxyConfig]
    private let serversProvider: () -> [ProxyConfig]
    private weak var connection: ConnectionManager?
    private let choose: (ProxyConfig) -> Void
    private var builtSnapshot: Snapshot?
    private var itemsByID: [(UUID, NSMenuItem)] = []

    init(title: String,
         groups: @escaping () -> [ProxyConfig] = { [] },
         servers: @escaping () -> [ProxyConfig],
         connection: ConnectionManager,
         choose: @escaping (ProxyConfig) -> Void) {
        self.groupsProvider = groups
        self.serversProvider = servers
        self.connection = connection
        self.choose = choose
        super.init(title: title)
        delegate = self
    }

    required init(coder: NSCoder) {
        fatalError("ServerSubmenu is created in code")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let groups = groupsProvider()
        let servers = serversProvider()
        let snapshot = Snapshot(
            groups: groups.map { Snapshot.Entry(id: $0.id, name: $0.name) },
            servers: servers.map { Snapshot.Entry(id: $0.id, name: $0.name) }
        )
        if snapshot != builtSnapshot {
            removeAllItems()
            itemsByID.removeAll(keepingCapacity: true)
            for group in groups {
                let item = MenuBarActionItem(group.name) { [choose] in choose(group) }
                addItem(item)
                itemsByID.append((group.id, item))
            }
            if !groups.isEmpty && !servers.isEmpty {
                addItem(.separator())
            }
            for server in servers {
                let item = MenuBarActionItem(server.name) { [choose] in choose(server) }
                addItem(item)
                itemsByID.append((server.id, item))
            }
            builtSnapshot = snapshot
        }
        let activeID = connection?.activeServerID
        for (id, item) in itemsByID {
            item.state = activeID == id ? .on : .off
        }
    }
}
