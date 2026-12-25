import Darwin
import Foundation

/// Shared snapshot & command channel between the non-sandboxed `Veil.app` host
/// and its sandboxed `VeilWidgets.appex` desktop widget extension.
///
/// Uses `~/Library/Application Support/XrayClient/` (via `getpwuid` so the
/// sandboxed extension resolves the real user home rather than its container
/// `Data` directory) paired with Darwin notifications for zero-latency
/// interactive widget actions — no restricted provisioning entitlements needed.
public enum WidgetShared {
    public static let commandNotificationName = "org.veil.app.widget.command"
    public static let widgetKind = "org.veil.app.widgets.status"

    public static var directoryURL: URL {
        let home: String
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            home = String(cString: dir)
        } else {
            home = NSHomeDirectory()
        }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/XrayClient", isDirectory: true)
    }

    public static var snapshotURL: URL {
        directoryURL.appendingPathComponent("widget-state.json")
    }

    public static var commandURL: URL {
        directoryURL.appendingPathComponent("widget-command.json")
    }

    public static func saveSnapshot(_ snapshot: WidgetSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        writePrivateFile(data, to: snapshotURL)
    }

    public static func loadSnapshot() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    public static func writeCommand(_ command: WidgetCommand) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(command) else { return }
        writePrivateFile(data, to: commandURL)
        postCommandNotification()
    }

    private static func writePrivateFile(_ data: Data, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Reads and deletes any pending widget command younger than 30 seconds.
    public static func consumeCommand() -> WidgetCommand? {
        let url = commandURL
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cmd = try? decoder.decode(WidgetCommand.self, from: data) else { return nil }
        guard Date().timeIntervalSince(cmd.issuedAt) < 30 else { return nil }
        return cmd
    }

    public static func postCommandNotification() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(commandNotificationName as CFString),
            nil,
            nil,
            true
        )
    }
}

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public struct ServerItem: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let flag: String
        public let protocolLabel: String
        public let pingMs: Int?
        public let isSelected: Bool

        public init(id: String,
                    name: String,
                    flag: String,
                    protocolLabel: String,
                    pingMs: Int?,
                    isSelected: Bool) {
            self.id = id
            self.name = name
            self.flag = flag
            self.protocolLabel = protocolLabel
            self.pingMs = pingMs
            self.isSelected = isSelected
        }
    }

    public var isConnected: Bool
    public var isConnecting: Bool
    public var modeLabel: String
    public var activeServerID: String?
    public var activeServerName: String
    public var activeServerFlag: String
    public var activePingMs: Int?
    public var connectedSince: Date?
    public var totalServers: Int
    public var servers: [ServerItem]
    public var updatedAt: Date

    public init(isConnected: Bool,
                isConnecting: Bool,
                modeLabel: String,
                activeServerID: String?,
                activeServerName: String,
                activeServerFlag: String,
                activePingMs: Int?,
                connectedSince: Date?,
                totalServers: Int,
                servers: [ServerItem],
                updatedAt: Date = Date()) {
        self.isConnected = isConnected
        self.isConnecting = isConnecting
        self.modeLabel = modeLabel
        self.activeServerID = activeServerID
        self.activeServerName = activeServerName
        self.activeServerFlag = activeServerFlag
        self.activePingMs = activePingMs
        self.connectedSince = connectedSince
        self.totalServers = totalServers
        self.servers = servers
        self.updatedAt = updatedAt
    }

    public static let placeholder = WidgetSnapshot(
        isConnected: true,
        isConnecting: false,
        modeLabel: "TUN",
        activeServerID: "demo-1",
        activeServerName: "Frankfurt Reality",
        activeServerFlag: "🇩🇪",
        activePingMs: 32,
        connectedSince: Date().addingTimeInterval(-3740),
        totalServers: 8,
        servers: [
            ServerItem(id: "demo-1", name: "Frankfurt Reality", flag: "🇩🇪", protocolLabel: "VLESS", pingMs: 32, isSelected: true),
            ServerItem(id: "demo-2", name: "Amsterdam Fast", flag: "🇳🇱", protocolLabel: "VLESS", pingMs: 41, isSelected: false),
            ServerItem(id: "demo-3", name: "Helsinki Direct", flag: "🇫🇮", protocolLabel: "Hysteria2", pingMs: 28, isSelected: false),
            ServerItem(id: "demo-4", name: "New York Core", flag: "🇺🇸", protocolLabel: "Trojan", pingMs: 112, isSelected: false),
            ServerItem(id: "demo-5", name: "Tokyo Edge", flag: "🇯🇵", protocolLabel: "VLESS", pingMs: 185, isSelected: false),
            ServerItem(id: "demo-6", name: "Singapore Plus", flag: "🇸🇬", protocolLabel: "SS", pingMs: 148, isSelected: false),
        ]
    )

    public static let empty = WidgetSnapshot(
        isConnected: false,
        isConnecting: false,
        modeLabel: "Proxy",
        activeServerID: nil,
        activeServerName: "No server selected",
        activeServerFlag: "",
        activePingMs: nil,
        connectedSince: nil,
        totalServers: 0,
        servers: []
    )
}

public struct WidgetCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case toggle
        case connect
        case disconnect
    }

    public let action: Action
    public let serverID: String?
    public let issuedAt: Date

    public init(action: Action, serverID: String? = nil, issuedAt: Date = Date()) {
        self.action = action
        self.serverID = serverID
        self.issuedAt = issuedAt
    }
}
