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

    @State private var text: String
    @State private var nameText = ""
    @State private var isLoading = false
    @State private var separateID = true
    @State private var sendID = true
    @State private var pendingID = DeviceID.shortened(UUID().uuidString)
    @State private var importTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showScanner = false
    @State private var requestAs: SubscriptionRequestProfile = .automatic
    @State private var httpRoleOverride: HTTPInputRole?
    @FocusState private var editorFocused: Bool

    init(subscriptionURL: String? = nil) {
        _text = State(initialValue: subscriptionURL ?? "")
        // A bare host with a port can otherwise be detected as an HTTP proxy.
        _httpRoleOverride = State(initialValue: subscriptionURL == nil ? nil : .subscription)
    }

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

    private var commitButtonTitle: String {
        switch input {
        case .subscription(let url):
            let existing = store.subscriptions.first { $0.url == url }
            return existing != nil ? loc("Update subscription") : loc("Add subscription")
        case .servers(let servers, _):
            return servers.count == 1 ? loc("Add server") : loc("Add servers")
        case .unrecognized:
            return loc("Add")
        }
    }

    var body: some View {
        Group {
            if showScanner {
                inlineScannerView
            } else {
                formView
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear { editorFocused = true; sendID = store.settings.sendHwid }
        .onDisappear { importTask?.cancel() }
    }

    private var inlineScannerView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { showScanner = false } label: {
                    Label(loc("Back"), systemImage: "chevron.left")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer()
                Text(loc("Point the camera at a QR code"))
                    .font(.headline)
                Spacer()
                Color.clear.frame(width: 48, height: 1)
            }

            CameraScannerView { scanned in
                append(scanned)
                showScanner = false
            }
            .frame(maxWidth: .infinity)
            .frame(height: 270)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var formView: some View {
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
                        if !isLoading { pendingID = DeviceID.shortened(UUID().uuidString) }
                        httpRoleOverride = nil
                        errorMessage = nil
                    }

                if text.isEmpty {
                    Text(loc("vless://, vmess://, trojan://, wireguard://, https://…/sub"))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .disabled(isLoading)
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
                GlassSegmentedControl(
                    selection: httpRoleBinding,
                    options: [
                        .init(value: HTTPInputRole.subscription, title: loc("Subscription")),
                        .init(value: HTTPInputRole.proxy, title: loc("Proxy"))
                    ],
                    compact: true
                )
            }

            if case .subscription(let url) = input {
                let existing = store.subscriptions.first { $0.url == url }
                let sendsID = existing?.sendsDeviceID(global: store.settings.sendHwid) ?? sendID
                if existing == nil {
                    Group {
                        Toggle(isOn: $sendID) {
                            HintLabel(loc("Send HWID with subscription requests"),
                                      loc("The provider receives your Mac model, OS version and User-Agent."))
                        }
                        if sendID {
                            Toggle(loc("Use a separate ID for this subscription"), isOn: $separateID)
                        }
                    }
                    .disabled(isLoading)
                } else {
                    HStack(spacing: 6) {
                        Text(loc(sendsID ? "The current device ID will be sent." : "No device ID will be sent."))
                            .font(.caption).foregroundStyle(.secondary)
                        InfoHint(loc("The provider receives your Mac model, OS version and User-Agent."))
                    }
                }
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
                .disabled(isLoading)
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
                Button(loc("Cancel")) { importTask?.cancel(); dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .keyboardShortcut(.cancelAction)
                Button(commitButtonTitle) { importTask = Task { await commit() } }
                    .buttonBorderShape(.capsule)
                    .glassProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(input == .unrecognized || isLoading)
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
                .font(.caption).foregroundStyle(VeilColors.connected)
                .lineLimit(1)
        case .subscription(let url):
            Label("\(loc("Subscription")): \(URL(string: url)?.host ?? url)",
                  systemImage: "arrow.down.circle")
                .font(.caption).foregroundStyle(VeilColors.connected)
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
                let existing = store.subscriptions.first { $0.url == url }
                let sendsID = existing?.sendsDeviceID(global: store.settings.sendHwid) ?? sendID
                let unique = existing == nil && sendsID && separateID
                let identifier = unique ? pendingID : (sendsID ? DeviceID.hwid(for: existing?.id) : nil)
                let profile = requestAs
                let requestedName = nameText
                let result = try await SubscriptionFetcher.fetch(
                    url,
                    hwid: identifier,
                    userAgent: profile.presetUserAgent ?? store.settings.userAgentOverride)
                guard !Task.isCancelled else { return }
                guard store.subscriptions.first(where: { $0.url == url })?.id == existing?.id else {
                    errorMessage = loc("The subscription changed. Try again.")
                    return
                }
                guard !result.servers.isEmpty else {
                    errorMessage = loc("The subscription returned no servers.")
                    return
                }
                let name = requestedName.isEmpty
                    ? (result.profileTitle ?? URL(string: url)?.host ?? loc("Subscription"))
                    : requestedName
                guard let id = store.addOrUpdateSubscription(
                    name: name, url: url, servers: result.servers,
                    groups: result.payload.groups, metadata: result.metadata,
                    format: result.payload.format, skipped: result.payload.skipped,
                    updating: existing?.id
                ) else { return }
                if unique, let identifier { DeviceID.setManual(identifier, for: id) }
                let global = store.settings.sendHwid
                store.mutateSubscription(id: id) { source in
                    if profile != .automatic { source.requestAs = profile }
                    if existing == nil {
                        source.sendHWID = sendsID == global ? nil : sendsID
                    }
                    if result.metadata.hwidStatus == .notSupported { source.sendHWID = false }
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
