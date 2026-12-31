import SwiftUI

struct RuleEditorSheet: View {
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss

    @State var rule: RoutingRule
    let isNew: Bool
    let servers: [ProxyConfig]
    let groups: [ServerGroup]
    let onSave: (RoutingRule) -> Void
    let onDelete: ((UUID) -> Void)?

    @State private var pickingApps = false
    @State private var showAdvanced = false
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if pickingApps {
                ProcessPickerSheet(selection: $rule.processNames) {
                    pickingApps = false
                }
            } else {
                editorContent
            }
        }
        .frame(width: 500)
        .onAppear {
            showAdvanced = !rule.port.isEmpty
                || !rule.network.isEmpty
                || rule.direction != .destination
                || !rule.protocols.isEmpty
        }
        .confirmationDialog(loc("Delete rule?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(loc("Delete rule"), role: .destructive) {
                onDelete?(rule.id)
                dismiss()
            }
            Button(loc("Cancel"), role: .cancel) {}
        }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(isNew ? loc("Add rule") : loc("Edit rule"))
                    .font(.headline)
                Spacer()
                Toggle("", isOn: $rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField(loc("Rule name"), text: $rule.name)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.primary.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )

                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                RuleTargetPicker(target: $rule.target,
                                 servers: servers,
                                 groups: groups,
                                 onChange: {})
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc("Apps")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.processNames,
                                   placeholder: loc("Executable name"),
                                   onChange: {}) {
                            Button {
                                pickingApps = true
                            } label: {
                                Label(loc("Choose…"), systemImage: "magnifyingglass")
                            }
                            .buttonBorderShape(.capsule)
                            .glassButton()
                            .controlSize(.small)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HintLabel(loc("Domains"),
                                  loc("A rule matches when every filled-in field matches. Domains: example.com, domain:example.com, keyword:google, geosite:netflix. IPs: 1.2.3.0/24, geoip:cn."))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.domains,
                                   placeholder: "example.com, geosite:netflix",
                                   monospaced: true,
                                   onChange: {})
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc("IPs / CIDR")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TokenChips(values: $rule.ips,
                                   placeholder: "1.2.3.0/24, geoip:cn",
                                   monospaced: true,
                                   onChange: {})
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showAdvanced.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showAdvanced ? 90 : 0))
                                    .frame(width: 10)
                                Text(loc("More"))
                                    .font(.caption.weight(.medium))
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if showAdvanced {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(loc("Port")).font(.caption).foregroundStyle(.secondary)
                                    TextField("443, 1000-2000", text: $rule.port)
                                        .textFieldStyle(.plain)
                                        .font(.system(.caption, design: .monospaced))
                                        .padding(.horizontal, 10)
                                        .frame(height: 28)
                                        .background(Color.primary.opacity(0.045),
                                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                                .allowsHitTesting(false)
                                        )
                                    GlassSegmentedControl(
                                        selection: $rule.network,
                                        options: [
                                            .init(value: "", title: loc("Any")),
                                            .init(value: "tcp", title: "TCP"),
                                            .init(value: "udp", title: "UDP")
                                        ],
                                        compact: true
                                    )
                                }
                                HStack(spacing: 8) {
                                    Text(loc("Port direction")).font(.caption).foregroundStyle(.secondary)
                                    GlassSegmentedControl(
                                        selection: $rule.direction,
                                        options: RuleDirection.allCases.map { .init(value: $0, title: loc($0.title)) },
                                        compact: true
                                    )
                                    Spacer()
                                }
                                if rule.direction == .source && !rule.ips.isEmpty {
                                    Text(loc("Source direction applies only to ports."))
                                        .font(.caption2).foregroundStyle(.orange)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(loc("Detected protocols")).font(.caption).foregroundStyle(.secondary)
                                    TokenChips(values: $rule.protocols,
                                               placeholder: "tls, quic, bittorrent, dns",
                                               monospaced: true,
                                               onChange: {})
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 360)

            HStack(spacing: 8) {
                if onDelete != nil {
                    Button(loc("Remove")) {
                        confirmDelete = true
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                }
                Spacer()
                Button(loc("Cancel")) { dismiss() }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .keyboardShortcut(.cancelAction)
                Button(loc("Save")) {
                    onSave(rule)
                    dismiss()
                }
                .buttonBorderShape(.capsule)
                .glassProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
    }
}
