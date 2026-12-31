import SwiftUI
import AppKit

/// AI access to Veil: the No AI switch, and the MCP config an assistant needs.
///
/// There is no token and no port. An assistant runs `Veil mcp` from this very
/// bundle, which talks to the app over a socket only this user can open; No AI
/// removes the socket altogether.
struct ControlAPISection: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(ControlServer.self) private var control
    @Environment(Loc.self) private var loc

    @State private var copied = false

    @ViewBuilder
    var body: some View {
        @Bindable var store = store
        Section {
            Toggle(isOn: $store.settings.noAI) {
                HintLabel(loc("No AI"),
                          loc("Block assistants from reading or changing Veil."))
            }
            .onChange(of: store.settings.noAI) { _, _ in apply() }

            if !store.settings.noAI {
                status
                Text(verbatim: mcpConfig)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                Button { copy(mcpConfig) } label: {
                    ZStack {
                        Text(loc("Copy MCP config")).opacity(copied ? 0 : 1)
                        Label(loc("Copied"), systemImage: "checkmark")
                            .foregroundStyle(VeilColors.connected)
                            .opacity(copied ? 1 : 0)
                    }
                }
                .buttonBorderShape(.capsule)
                .glassButton()
            }
        } header: {
            Text(loc("AI agents (MCP)"))
        } footer: {
            Text(loc("Add this to Claude, Cursor or any MCP client. It works only for your user account, and while No AI is off it can change where your traffic goes."))
                .font(.caption2)
        }
    }

    private var status: some View {
        HStack(spacing: 6) {
            if control.isRunning {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(VeilColors.connected)
                Text(loc("Ready for assistants")).font(.caption)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(control.lastError ?? loc("Not listening"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    /// The snippet for an MCP client, pointing at the binary that is running
    /// now — `/Applications` or wherever the user keeps Veil.
    private var mcpConfig: String {
        let path = Bundle.main.executablePath ?? "/Applications/Veil.app/Contents/MacOS/Veil"
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "mcpServers": {
            "veil": {
              "command": "\(escaped)",
              "args": [
                "mcp"
              ]
            }
          }
        }
        """
    }

    // MARK: - Actions

    private func apply() {
        store.save()
        control.sync(settings: store.settings, store: store, connection: connection)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
