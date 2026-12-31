#if os(macOS)
import AppKit
import SwiftUI

/// Shared state machine for collecting and copying a redacted diagnostics report
/// from `ConnectionHeader`, `LogPaneContent`, and `SettingsView`.
///
/// Guarantees one consistent lifecycle across every entry point:
/// `idle` → `collecting` (disabled + spinner, bounded timeout) →
/// `copied` (auto-reset after 2.5s) or `failed` (inline Retry).
/// Never publishes a stale report if `clearLogs()` ran while collecting.
@MainActor
@Observable
final class CopyDiagnosticsController {
    enum Phase: Equatable {
        case idle
        case collecting
        case copied
        case partialCopied
        case failed
    }

    private(set) var phase: Phase = .idle
    private var activeTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?

    var isCollecting: Bool { phase == .collecting }

    func copy(store: ServerStore, connection: ConnectionManager) {
        guard phase != .collecting else { return }
        resetTask?.cancel()
        resetTask = nil
        activeTask?.cancel()
        phase = .collecting

        let collector = Task { @MainActor in
            await Diagnostics.collectOutcome(store: store, connection: connection)
        }
        activeTask = Task { @MainActor [weak self] in
            let timer = Task {
                try? await Task.sleep(for: .seconds(5))
                collector.cancel()
            }
            let outcome = await collector.value
            timer.cancel()
            guard let self, !Task.isCancelled else { return }
            guard let outcome else {
                self.phase = .idle
                return
            }
            NSPasteboard.general.clearContents()
            let ok = NSPasteboard.general.setString(outcome.report, forType: .string)
            self.phase = ok ? (outcome.helperUnavailable ? .partialCopied : .copied) : .failed
            self.scheduleReset()
        }
    }

    private func scheduleReset() {
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            self?.phase = .idle
        }
    }
}

/// Compact capsule button used in `ConnectionHeader` and `SettingsView`.
struct CopyDiagnosticsButton: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    @State private var controller = CopyDiagnosticsController()
    var prominent: Bool = false

    var body: some View {
        Button {
            controller.copy(store: store, connection: connection)
        } label: {
            ZStack {
                // Invisible widest label reserves horizontal width across phases so sibling buttons never shift.
                HStack(spacing: 5) {
                    Image(systemName: "doc.badge.gearshape")
                    Text(loc("Copy diagnostics"))
                }
                .opacity(0)

                HStack(spacing: 5) {
                    switch controller.phase {
                    case .collecting:
                        ProgressView().controlSize(.small)
                    case .copied, .partialCopied:
                        Image(systemName: "checkmark")
                    case .failed:
                        Image(systemName: "exclamationmark.triangle")
                    case .idle:
                        Image(systemName: "doc.badge.gearshape")
                    }
                    Text(label)
                        .lineLimit(1)
                }
            }
        }
        .buttonBorderShape(.capsule)
        .modifier(DiagnosticsButtonStyle(prominent: prominent))
        .tint(tintColor)
        .disabled(controller.isCollecting)
        .help(loc("Copies a report with subscription URLs, tokens and IDs removed."))
        .accessibilityLabel(label)
    }

    private var label: String {
        switch controller.phase {
        case .idle:          return loc("Copy diagnostics")
        case .collecting:    return loc("Preparing…")
        case .copied:        return loc("Diagnostics copied")
        case .partialCopied: return loc("Diagnostics copied")
        case .failed:        return loc("Couldn't copy diagnostics")
        }
    }

    private var tintColor: Color? {
        switch controller.phase {
        case .copied:        return VeilColors.connected
        case .partialCopied: return .orange
        case .failed:        return .red
        default:             return nil
        }
    }
}

private struct DiagnosticsButtonStyle: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if prominent {
            content.glassProminentButton()
        } else {
            content.glassButton()
        }
    }
}

/// Isolated toolbar icon button so `LogPaneContent`'s `Equatable` contract
/// (`lhs.text == rhs.text`) is untouched and diagnostics stay available even
/// when logs are empty or filtered.
struct CopyDiagnosticsIconButton: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    @State private var controller = CopyDiagnosticsController()
    @State private var isHovered = false

    var body: some View {
        Button {
            controller.copy(store: store, connection: connection)
        } label: {
            Group {
                switch controller.phase {
                case .collecting:
                    ProgressView().controlSize(.small)
                case .copied:
                    Image(systemName: "checkmark").foregroundStyle(VeilColors.connected)
                case .partialCopied:
                    Image(systemName: "checkmark").foregroundStyle(.orange)
                case .failed:
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                case .idle:
                    Image(systemName: "stethoscope")
                        .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered && !controller.isCollecting ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(controller.isCollecting)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var helpText: String {
        switch controller.phase {
        case .idle:          return loc("Copy diagnostics")
        case .collecting:    return loc("Preparing…")
        case .copied, .partialCopied: return loc("Diagnostics copied")
        case .failed:        return loc("Couldn't copy diagnostics")
        }
    }
}
#endif
