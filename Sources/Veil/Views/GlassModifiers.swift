import SwiftUI

// MARK: - Liquid Glass styling (macOS 26+) with graceful fallback

extension View {
    /// Applies the Liquid Glass button style on macOS 26+, falling back to the
    /// bordered style on earlier releases so the app still builds and runs on
    /// the .macOS(.v14) deployment target.
    @ViewBuilder
    func glassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// Prominent Liquid Glass variant for primary actions (e.g. Connect).
    @ViewBuilder
    func glassProminentButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    /// Floating Liquid Glass capsule container for grouped dock controls.
    @ViewBuilder
    func dockCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }

    /// Accent-tinted Liquid Glass capsule for the primary dock button.
    @ViewBuilder
    func dockPrimaryCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(.accentColor).interactive(), in: Capsule(style: .continuous))
        } else {
            self
                .background(Color.accentColor, in: Capsule(style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }
}

/// Center dock pill: shows live network throughput (↓ / ↑) while connected,
/// and total / alive server counts while disconnected. Isolated in its own
/// view so the 1-second traffic tick never redraws the server list.
struct DockStatusPill: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(Loc.self) private var loc

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let traffic: TrafficMonitor

    private static let emerald = Color(red: 0.204, green: 0.780, blue: 0.482)

    private var totalServers: Int { store.allServers.count }

    private var aliveServers: Int {
        store.allServers.reduce(into: 0) { count, server in
            if let outer = pinger.latency(for: server.id), outer != nil {
                count += 1
            }
        }
    }

    var body: some View {
        Group {
            if connection.isConnected {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Self.emerald)
                        Text(Self.formatRate(traffic.rxPerSec))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .frame(minWidth: 58, alignment: .leading)
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 12)

                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        Text(Self.formatRate(traffic.txPerSec))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .frame(minWidth: 58, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .dockCapsule()
                .transition(.opacity)
            } else if totalServers > 0 {
                HStack(spacing: 7) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(String(format: loc("%d servers"), totalServers))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    if pinger.hasResults {
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 12)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(aliveServers > 0 ? Self.emerald : Color.red)
                                .frame(width: 6, height: 6)
                            Text(verbatim: "\(aliveServers)")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                        .help(loc("Alive"))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .dockCapsule()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: connection.isConnected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: traffic.rxPerSec)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: traffic.txPerSec)
    }

    private static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 100 {
            return "0 KB/s"
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024)
        } else {
            return String(format: "%.1f MB/s", bytesPerSec / (1024 * 1024))
        }
    }
}

/// Tactile icon button that lives inside a grouped floating glass capsule.
struct DockIconButton: View {
    let systemImage: String
    let title: String
    var isActive: Bool = false
    var isBusy: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                }
            }
            .frame(width: 30, height: 26)
            .background {
                if isActive {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                } else if isHovered && !isDisabled {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.1))
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
