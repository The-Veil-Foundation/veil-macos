import SwiftUI

/// Elevated neutral status card directly below the seamless titlebar — no
/// divider lines and no coloured background tint.
struct ConnectionHeader: View {
    @Environment(\.compactLayout) private var compact
    @Environment(\.isAMOLED) private var isAMOLED
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    @State private var showFailureDetails = false

    private var hasDegradedProxy: Bool {
        connection.degradedReason != nil || connection.proxyRestoreError != nil
    }

    private var hasDiagnosticStrip: Bool {
        if hasDegradedProxy { return true }
        if case .failed = connection.state { return true }
        return connection.visiblePreviousFailure != nil
    }

    private var statusTitleColor: Color {
        if hasDegradedProxy { return .orange }
        switch connection.state {
        case .connected:    return .primary
        case .connecting:   return .orange
        case .failed:       return .red
        case .disconnected: return .secondary
        }
    }

    var body: some View {
        let selected = store.server(withID: store.selectedServerID)
        // The narrow window has no room for status, mode and button on one
        // line, so the controls drop to a row of their own.
        return VStack(alignment: .leading, spacing: 10) {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) { status(selected: selected); Spacer(minLength: 0) }
                    HStack(spacing: 10) {
                        modePicker
                        Spacer(minLength: 0)
                        connectButton(selected: selected)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    status(selected: selected)
                    Spacer(minLength: 8)
                    modePicker
                    connectButton(selected: selected)
                }
            }

            if hasDiagnosticStrip {
                diagnosticStrip
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isAMOLED ? Color.white.opacity(0.055) : Color.primary.opacity(0.045))
                WindowDragArea()
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isAMOLED ? Color.white.opacity(0.11) : Color.primary.opacity(0.08),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        )
        .shadow(color: isAMOLED ? .clear : .black.opacity(0.06), radius: 6, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .animation(.snappy(duration: 0.26), value: connection.state)
        .onChange(of: connection.lastFailure?.id) { _, _ in
            showFailureDetails = false
        }
    }

    private var shieldSymbolName: String {
        if hasDegradedProxy { return "exclamationmark.shield" }
        switch connection.state {
        case .connected:    return "shield.lefthalf.filled"
        case .connecting:   return "shield"
        case .disconnected, .failed: return "shield.slash"
        }
    }

    @ViewBuilder
    private var diagnosticStrip: some View {
        if let restoreError = connection.proxyRestoreError {
            failureCard(
                tint: .red,
                symbol: "exclamationmark.triangle.fill",
                title: loc("System proxy settings need attention"),
                subtitle: connection.isRestoringProxy ? loc("Restoring proxy settings…") : nil,
                details: restoreError,
                primaryAction: {
                    Button {
                        connection.retryRestoreProxySettings()
                    } label: {
                        ZStack {
                            Text(loc("Restore settings"))
                                .opacity(connection.isRestoringProxy ? 0 : 1)
                            if connection.isRestoringProxy {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .disabled(connection.isRestoringProxy)
                }
            )
        } else if let degraded = connection.degradedReason {
            failureCard(
                tint: .orange,
                symbol: "exclamationmark.triangle.fill",
                title: loc("Traffic may bypass Veil."),
                subtitle: nil,
                details: degraded,
                primaryAction: { EmptyView() }
            )
        } else if case .failed(let message) = connection.state {
            let failure = connection.lastFailure
            let subtitle: String? = {
                guard let rolledBack = failure?.rolledBack else { return nil }
                return rolledBack
                    ? loc("Your previous proxy settings were restored.")
                    : loc("System proxy settings need attention")
            }()
            let details: String? = {
                guard let failure else { return message }
                var lines: [String] = []
                lines.append("stage: \(failure.stage)")
                lines.append("attempt: \(failure.attemptID)")
                if let iface = failure.interface { lines.append("interface: \(iface)") }
                if let service = failure.service { lines.append("service: \(Redaction.safeServiceLabel(service))") }
                if let strategy = failure.selectionStrategy { lines.append("strategy: \(strategy)") }
                if let detail = failure.detail { lines.append(detail) }
                if let rbErr = failure.rollbackError { lines.append("rollback: \(rbErr)") }
                return lines.joined(separator: "\n")
            }()
            failureCard(
                tint: .red,
                symbol: "exclamationmark.triangle.fill",
                title: loc(message),
                subtitle: subtitle,
                details: details,
                primaryAction: { EmptyView() }
            )
        } else if let prev = connection.visiblePreviousFailure {
            previousFailureCard(prev)
        }
    }

    @ViewBuilder
    private func failureCard<Primary: View>(
        tint: Color,
        symbol: String,
        title: String,
        subtitle: String?,
        details: String?,
        @ViewBuilder primaryAction: () -> Primary
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    failureHeaderText(tint: tint, symbol: symbol, title: title, subtitle: subtitle)
                    HStack(spacing: 8) {
                        primaryAction()
                        CopyDiagnosticsButton()
                        if details != nil {
                            detailsToggleButton
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    failureHeaderText(tint: tint, symbol: symbol, title: title, subtitle: subtitle)
                    Spacer(minLength: 6)
                    primaryAction()
                    CopyDiagnosticsButton()
                    if details != nil {
                        detailsToggleButton
                    }
                }
            }

            if showFailureDetails, let details, !details.isEmpty {
                ScrollView {
                    Text(verbatim: details)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func failureHeaderText(tint: Color, symbol: String, title: String, subtitle: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var detailsToggleButton: some View {
        Button(showFailureDetails ? loc("Hide details") : loc("Show details")) {
            withAnimation(.snappy(duration: 0.18)) { showFailureDetails.toggle() }
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func previousFailureCard(_ failure: ConnectionManager.FailureSnapshot) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(loc("Previous connection failed."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            CopyDiagnosticsButton()
                .controlSize(.small)
            Button {
                connection.dismissPreviousFailure()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(loc("Close"))
            .accessibilityLabel(loc("Close"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func status(selected: ProxyConfig?) -> some View {
        ZStack {
            Circle()
                .fill(statusColor.opacity(connection.isConnected ? 0.14 : 0.12))
                .frame(width: 42, height: 42)
            Image(systemName: shieldSymbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(statusColor)
                .contentTransition(.symbolEffect(.replace))
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(statusLabel)
                .font(.headline)
                .foregroundStyle(statusTitleColor)
                .lineLimit(1)
            if connection.isConnected {
                HStack(spacing: 8) {
                    Text(verbatim: connection.activeServerName)
                    // Drawn by the system from the start date: no app
                    // timer, no redraw of anything else once a second.
                    if let since = connection.connectedSince {
                        Text(since, style: .timer)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
            } else if let selected {
                Text(selected.name)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(loc("Select a server")).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var modePicker: some View {
        @Bindable var conn = connection
        return GlassSegmentedControl(
            selection: Binding(
                get: { conn.mode },
                set: { newMode in
                    guard newMode != conn.mode else { return }
                    conn.mode = newMode
                    store.settings.mode = newMode
                    store.save()
                }
            ),
            options: [
                .init(value: .systemProxy, title: loc("Proxy")),
                .init(value: .tun, title: loc("TUN")),
            ]
        )
        .disabled(connection.isConnected || connection.state == .connecting)
        .help(loc(connection.mode.subtitle))
    }

    @ViewBuilder
    private func connectButton(selected: ProxyConfig?) -> some View {
        let isActive = connection.isConnected || connection.state == .connecting
        let button = Button {
            withAnimation(.snappy(duration: 0.26)) {
                if isActive {
                    connection.disconnect()
                } else if let s = selected {
                    connection.connect(to: s)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if connection.state == .connecting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: isActive ? "stop.fill" : "bolt.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(connectButtonTitle)
            }
            .frame(minWidth: 96)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(!isActive && selected == nil)
        .animation(.snappy(duration: 0.24), value: connection.state)

        if isActive {
            button.glassButton()
        } else {
            button.glassProminentButton().tint(.accentColor)
        }
    }

    private var connectButtonTitle: String {
        if connection.isConnected || connection.state == .connecting {
            return loc("Disconnect")
        }
        if case .failed = connection.state {
            return loc("Retry")
        }
        return loc("Connect")
    }

    private var statusLabel: String {
        if connection.degradedReason != nil {
            return loc("Proxy unavailable")
        }
        switch connection.state {
        case .disconnected: return loc("Disconnected")
        case .connecting:   return loc("Connecting…")
        case .connected:    return loc("Connected")
        case .failed:       return loc("Connection failed")
        }
    }

    private var statusColor: Color {
        if hasDegradedProxy { return .orange }
        switch connection.state {
        case .connected:    return VeilColors.connected
        case .connecting:   return .orange
        case .failed:       return .red
        case .disconnected: return .secondary
        }
    }
}
