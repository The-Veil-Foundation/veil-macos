import AppIntents
import SwiftUI
import VeilWidgetShared
import WidgetKit

// MARK: - Root Entry View

struct VeilWidgetEntryView: View {
    let entry: VeilWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                VeilSmallWidgetView(snapshot: entry.snapshot)
            case .systemMedium:
                VeilMediumWidgetView(snapshot: entry.snapshot)
            case .systemLarge:
                VeilLargeWidgetView(snapshot: entry.snapshot)
            default:
                VeilSmallWidgetView(snapshot: entry.snapshot)
            }
        }
        .containerBackground(for: .widget) {
            WidgetSurfaceBackground(snapshot: entry.snapshot)
        }
    }
}

// MARK: - Ambient Background

private struct WidgetSurfaceBackground: View {
    let snapshot: WidgetSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if renderingMode != .fullColor {
            Color.clear
        } else {
            ZStack {
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(red: 0.08, green: 0.09, blue: 0.11),
                           Color(red: 0.05, green: 0.06, blue: 0.08)]
                        : [Color(red: 0.98, green: 0.985, blue: 0.995),
                           Color(red: 0.93, green: 0.945, blue: 0.97)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Subtle state aura in the top-left behind the Veil emblem.
                RadialGradient(
                    colors: [
                        auraColor.opacity(colorScheme == .dark ? 0.28 : 0.18),
                        auraColor.opacity(0)
                    ],
                    center: .topLeading,
                    startRadius: 4,
                    endRadius: 150
                )
            }
        }
    }

    private var auraColor: Color {
        if snapshot.isConnected { return Color(red: 0.14, green: 0.78, blue: 0.56) }
        if snapshot.isConnecting { return .orange }
        return Color.accentColor.opacity(0.6)
    }
}

// MARK: - Small Widget

private struct VeilSmallWidgetView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top bar: emblem + mode pill.
            HStack(alignment: .center, spacing: 6) {
                StatusEmblem(snapshot: snapshot, size: 30)
                Spacer(minLength: 4)
                ModeBadge(label: snapshot.modeLabel, isConnected: snapshot.isConnected)
            }

            Spacer(minLength: 8)

            // Status & active server.
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor(snapshot))
                        .frame(width: 6, height: 6)
                        .widgetAccentable()
                    Text(statusTitle(snapshot))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor(snapshot))
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    if !snapshot.activeServerFlag.isEmpty {
                        Text(snapshot.activeServerFlag)
                            .font(.subheadline)
                    }
                    Text(snapshot.activeServerName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                // Live uptime timer when connected, or ping / server count.
                HStack(spacing: 6) {
                    if snapshot.isConnected, let since = snapshot.connectedSince {
                        Text(since, style: .timer)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if snapshot.totalServers > 0 {
                        Text("\(snapshot.totalServers) servers")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let ping = snapshot.activePingMs {
                        PingBadge(ms: ping)
                    }
                }
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Interactive Connect / Disconnect pill.
            ConnectActionButton(snapshot: snapshot, compact: true)
        }
        .padding(2)
    }
}

// MARK: - Medium Widget

private struct VeilMediumWidgetView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        HStack(spacing: 12) {
            // Left pane: status, active server, interactive toggle.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    StatusEmblem(snapshot: snapshot, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Veil")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(statusTitle(snapshot))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(statusColor(snapshot))
                            .widgetAccentable()
                    }
                    Spacer(minLength: 4)
                    ModeBadge(label: snapshot.modeLabel, isConnected: snapshot.isConnected)
                }

                Spacer(minLength: 6)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if !snapshot.activeServerFlag.isEmpty {
                            Text(snapshot.activeServerFlag)
                                .font(.callout)
                        }
                        Text(snapshot.activeServerName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if snapshot.isConnected, let since = snapshot.connectedSince {
                            Label {
                                Text(since, style: .timer)
                                    .monospacedDigit()
                            } icon: {
                                Image(systemName: "clock")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        } else if snapshot.totalServers > 0 {
                            Text("\(snapshot.totalServers) servers")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let ping = snapshot.activePingMs {
                            PingBadge(ms: ping)
                        }
                    }
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                ConnectActionButton(snapshot: snapshot, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Hairline separator.
            Rectangle()
                .fill(Color.primary.opacity(0.09))
                .frame(width: 0.75)
                .padding(.vertical, 4)

            // Right pane: quick server switcher (top 3).
            VStack(alignment: .leading, spacing: 5) {
                Text("QUICK SWITCH")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)

                if snapshot.servers.isEmpty {
                    Spacer()
                    Text("Add a server in Veil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Spacer()
                } else {
                    VStack(spacing: 5) {
                        ForEach(snapshot.servers.prefix(3)) { server in
                            ServerRowButton(server: server,
                                            isLiveConnected: snapshot.isConnected && server.isSelected,
                                            showProtocol: false)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(2)
    }
}

// MARK: - Large Widget

private struct VeilLargeWidgetView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header card: status + active server + toggle button.
            HStack(spacing: 10) {
                StatusEmblem(snapshot: snapshot, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(statusTitle(snapshot))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(statusColor(snapshot))
                            .widgetAccentable()
                        ModeBadge(label: snapshot.modeLabel, isConnected: snapshot.isConnected)
                    }
                    HStack(spacing: 5) {
                        if !snapshot.activeServerFlag.isEmpty {
                            Text(snapshot.activeServerFlag)
                                .font(.callout)
                        }
                        Text(snapshot.activeServerName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let ping = snapshot.activePingMs {
                            PingBadge(ms: ping)
                        }
                    }
                    if snapshot.isConnected, let since = snapshot.connectedSince {
                        Text(since, style: .timer)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                ConnectActionButton(snapshot: snapshot, compact: false)
                    .fixedSize()
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            // Quick switch list (up to 6 servers).
            HStack {
                Text("SERVERS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if snapshot.totalServers > 0 {
                    Text("\(snapshot.totalServers) total")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 2)

            if snapshot.servers.isEmpty {
                Spacer()
                VStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Open Veil to add servers")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                VStack(spacing: 5) {
                    ForEach(snapshot.servers.prefix(6)) { server in
                        ServerRowButton(server: server,
                                        isLiveConnected: snapshot.isConnected && server.isSelected,
                                        showProtocol: true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(2)
    }
}

// MARK: - Reusable Components

private struct StatusEmblem: View {
    let snapshot: WidgetSnapshot
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(statusColor(snapshot).opacity(snapshot.isConnected ? 0.20 : 0.12))
            Circle()
                .strokeBorder(statusColor(snapshot).opacity(snapshot.isConnected ? 0.45 : 0.22),
                              lineWidth: 0.75)
            Image(systemName: snapshot.isConnected ? "shield.lefthalf.filled.badge.checkmark"
                  : (snapshot.isConnecting ? "bolt.shield.fill" : "shield.fill"))
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(statusColor(snapshot))
                .widgetAccentable()
        }
        .frame(width: size, height: size)
    }
}

private struct ModeBadge: View {
    let label: String
    let isConnected: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(isConnected ? .primary : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
    }
}

private struct PingBadge: View {
    let ms: Int

    var body: some View {
        Text("\(ms) ms")
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(pingColor)
    }

    private var pingColor: Color {
        if ms < 90 { return Color(red: 0.18, green: 0.78, blue: 0.52) }
        if ms < 180 { return .orange }
        return .red
    }
}

private struct ConnectActionButton: View {
    let snapshot: WidgetSnapshot
    let compact: Bool
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Button(intent: ToggleVeilConnectionIntent()) {
            HStack(spacing: 5) {
                Image(systemName: "power")
                    .font(.system(size: compact ? 11 : 12, weight: .bold))
                Text(buttonLabel)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: compact ? .infinity : nil)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 6.5 : 7.5)
            .background(
                Capsule(style: .continuous)
                    .fill(backgroundFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .widgetAccentable()
    }

    private var isActive: Bool {
        snapshot.isConnected || snapshot.isConnecting
    }

    private var buttonLabel: String {
        if snapshot.isConnected { return "Disconnect" }
        if snapshot.isConnecting { return "Stop" }
        return "Connect"
    }

    private var foregroundColor: Color {
        if renderingMode != .fullColor { return .primary }
        return isActive ? Color(red: 1.0, green: 0.36, blue: 0.36) : .white
    }

    private var backgroundFill: Color {
        if renderingMode != .fullColor { return Color.primary.opacity(0.14) }
        return isActive
            ? Color.red.opacity(0.16)
            : Color(red: 0.14, green: 0.52, blue: 0.98)
    }

    private var borderColor: Color {
        if renderingMode != .fullColor { return Color.primary.opacity(0.18) }
        return isActive ? Color.red.opacity(0.32) : Color.white.opacity(0.22)
    }
}

private struct ServerRowButton: View {
    let server: WidgetSnapshot.ServerItem
    let isLiveConnected: Bool
    let showProtocol: Bool

    var body: some View {
        Button(intent: SwitchVeilServerIntent(serverID: server.id)) {
            HStack(spacing: 6) {
                if !server.flag.isEmpty {
                    Text(server.flag)
                        .font(.system(size: 13))
                } else {
                    Image(systemName: "server.rack")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Text(server.name)
                    .font(.system(size: 11.5, weight: server.isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if showProtocol, !server.protocolLabel.isEmpty {
                    Text(server.protocolLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }

                if let ping = server.pingMs {
                    PingBadge(ms: ping)
                }

                if isLiveConnected {
                    Circle()
                        .fill(Color(red: 0.18, green: 0.80, blue: 0.54))
                        .frame(width: 6, height: 6)
                        .widgetAccentable()
                } else if server.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(rowFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(rowBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var rowFill: Color {
        if isLiveConnected {
            return Color(red: 0.14, green: 0.78, blue: 0.56).opacity(0.15)
        }
        return server.isSelected ? Color.primary.opacity(0.09) : Color.primary.opacity(0.045)
    }

    private var rowBorder: Color {
        if isLiveConnected {
            return Color(red: 0.14, green: 0.78, blue: 0.56).opacity(0.32)
        }
        return Color.primary.opacity(server.isSelected ? 0.14 : 0.06)
    }
}

private func statusTitle(_ snapshot: WidgetSnapshot) -> String {
    if snapshot.isConnected { return "Connected" }
    if snapshot.isConnecting { return "Connecting…" }
    return "Disconnected"
}

private func statusColor(_ snapshot: WidgetSnapshot) -> Color {
    if snapshot.isConnected { return Color(red: 0.16, green: 0.80, blue: 0.55) }
    if snapshot.isConnecting { return .orange }
    return .secondary
}
