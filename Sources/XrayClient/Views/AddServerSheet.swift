import SwiftUI
import UniformTypeIdentifiers

/// The single "add something" sheet.
///
/// There is deliberately no subscription-vs-link choice: the user pastes,
/// scans or imports whatever they have and `AddInputClassifier` works out
/// which it is. The sheet reports what it found and does the right thing.
struct AddServerSheet: View {
    @Environment(ServerStore.self) private var store
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var nameText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showScanner = false
    @State private var requestAs: SubscriptionRequestProfile = .automatic
    @State private var httpRoleOverride: HTTPInputRole?
    @FocusState private var editorFocused: Bool

    private var ambiguousHTTP: String? { AddInputClassifier.ambiguousHTTPURL(text) }
    private var autoInput: AddInput { AddInputClassifier.classify(text) }
    private var input: AddInput {
        AddInputClassifier.classify(text, httpPreference: httpRoleOverride)
    }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var httpRoleBinding: Binding<HTTPInputRole> {
        Binding(
            get: {
                if let httpRoleOverride { return httpRoleOverride }
                if case .servers = autoInput { return .proxy }
                return .subscription
            },
            set: {
                httpRoleOverride = $0
                errorMessage = nil
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("Add"))
                        .font(.headline)
                    Text(loc("Paste a link, subscription URL or config"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    sheetIconButton(systemImage: "qrcode", title: loc("From image…")) {
                        importFromImage()
                    }
                    sheetIconButton(systemImage: "camera", title: loc("Scan camera")) {
                        showScanner = true
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .focused($editorFocused)
                    .padding(8)
                    .frame(minHeight: 124, maxHeight: 180)
                    .onChange(of: text) { _, _ in
                        httpRoleOverride = nil
                        errorMessage = nil
                    }

                if text.isEmpty {
                    Text(loc("vless:// · vmess:// · trojan:// · ss:// · wireguard:// · socks5:// · http:// · https://…/sub"))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        editorFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.10),
                        lineWidth: editorFocused ? 1 : 0.5
                    )
                    .allowsHitTesting(false)
            )

            if ambiguousHTTP != nil {
                Picker("", selection: httpRoleBinding) {
                    Text(loc("Subscription")).tag(HTTPInputRole.subscription)
                    Text(loc("Proxy")).tag(HTTPInputRole.proxy)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            if case .subscription = input {
                HStack(spacing: 8) {
                    TextField(loc("Name (optional)"), text: $nameText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    // Custom stays on the Sources page, next to the field it needs.
                    Picker(loc("Request as"), selection: $requestAs) {
                        ForEach(SubscriptionRequestProfile.allCases.filter { $0 != .custom }) { option in
                            Text(loc(option.label)).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if !isEmpty {
                    detectionLine
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Button(loc("Cancel")) { dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                Button(loc("Add")) { Task { await commit() } }
                    .buttonBorderShape(.capsule)
                    .glassProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(input == .unrecognized || isLoading)
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear { editorFocused = true }
        .sheet(isPresented: $showScanner) {
            ScannerSheet { scanned in
                append(scanned)
                showScanner = false
            }
        }
    }

    private func sheetIconButton(
        systemImage: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 26)
                .background(Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    /// Live feedback so the user can see the app understood the paste before
    /// committing to it.
    @ViewBuilder
    private var detectionLine: some View {
        switch input {
        case .servers(let servers, _):
            // Never interpolate a count into a translated noun — plural forms
            // differ per language. "Label: N" reads correctly everywhere.
            Label(servers.count == 1
                  ? "\(loc("Server")): \(servers[0].name)"
                  : "\(loc("Servers found")): \(servers.count)",
                  systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.green)
                .lineLimit(1)
        case .subscription(let url):
            Label("\(loc("Subscription")) · \(URL(string: url)?.host ?? url)",
                  systemImage: "arrow.down.circle")
                .font(.caption).foregroundStyle(.green)
                .lineLimit(1)
        case .unrecognized:
            Label(loc("Not a link or subscription URL"), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .lineLimit(1)
        }
    }

    /// Appends a scanned/decoded payload to the text box (newline-separated).
    private func append(_ payload: String) {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        errorMessage = nil
        text += text.isEmpty ? trimmed : "\n" + trimmed
    }

    /// Opens an image file and decodes a QR-code link from it.
    private func importFromImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let payload = QRCode.decode(fileURL: url) else {
            errorMessage = loc("No QR code found in that image.")
            return
        }
        append(payload)
    }

    private func commit() async {
        errorMessage = nil
        switch input {
        case .servers(let servers, let groups):
            store.addManualServers(servers, groups: groups)
            dismiss()

        case .subscription(let url):
            isLoading = true
            defer { isLoading = false }
            do {
                let result = try await SubscriptionFetcher.fetch(
                    url,
                    hwid: store.settings.sendHwid ? DeviceID.hwid : nil,
                    userAgent: requestAs.presetUserAgent ?? store.settings.userAgentOverride)
                guard !result.servers.isEmpty else {
                    errorMessage = loc("The subscription returned no servers.")
                    return
                }
                let name = nameText.isEmpty
                    ? (result.profileTitle ?? URL(string: url)?.host ?? loc("Subscription"))
                    : nameText
                store.addOrUpdateSubscription(name: name, url: url,
                                              servers: result.servers,
                                              groups: result.payload.groups,
                                              metadata: result.metadata,
                                              format: result.payload.format,
                                              skipped: result.payload.skipped)
                if requestAs != .automatic,
                   let added = store.subscriptions.first(where: { $0.url == url }) {
                    store.mutateSubscription(id: added.id) { $0.requestAs = requestAs }
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }

        case .unrecognized:
            errorMessage = loc("Not a link or subscription URL")
        }
    }
}

/// A small sheet wrapping the live camera scanner.
struct ScannerSheet: View {
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss
    var onScan: (String) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(loc("Point the camera at a QR code")).font(.headline)
            CameraScannerView { value in onScan(value) }
                .frame(width: 360, height: 270)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button(loc("Cancel")) { dismiss() }
                .buttonBorderShape(.capsule)
                .glassButton()
        }
        .padding(16)
        .frame(width: 400)
    }
}
