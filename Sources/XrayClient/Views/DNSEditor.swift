import SwiftUI

/// The resolver: which servers answer, which names go where, and what leaks.
///
/// DNS is where a tunnel usually leaks: the traffic goes through the proxy but
/// the lookup that preceded it went to the ISP in clear text. The defaults here
/// resolve proxied names through the tunnel and keep only the bootstrap lookup
/// — the one that turns the proxy's own hostname into an address — outside it.
struct DNSEditor: View {
    @Binding var dns: DNSSettings
    var servers: [ProxyConfig]
    var groups: [ServerGroup]
    var onChange: () -> Void

    @Environment(Loc.self) private var loc

    var body: some View {
        Form {
            generalSection
            serversSection
        }
        .formStyle(.grouped)
        .amoledScrollBackground()
    }

    // MARK: - General

    private var generalSection: some View {
        Section {
            Toggle(loc("Handle DNS in the tunnel"), isOn: $dns.enabled)
                .onChange(of: dns.enabled) { _, _ in onChange() }

            if !dns.enabled {
                Label(loc("With this off, names are resolved by your network's own resolver — the tunnel carries the connection, but a domain that resolver blocks or poisons stays broken."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Toggle(loc("IPv4 only"), isOn: Binding(
                get: { dns.strategy == "ipv4_only" },
                set: { ipv4Only in
                    dns.strategy = ipv4Only ? "ipv4_only" : "prefer_ipv4"
                    onChange()
                }
            ))

            Toggle(loc("FakeIP"), isOn: $dns.fakeIPEnabled)
                .onChange(of: dns.fakeIPEnabled) { _, _ in onChange() }
            if dns.fakeIPEnabled {
                Text(loc("Answers instantly from a private range and keeps the domain visible to rules. Breaks software that resolves names itself."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        } header: {
            Text(loc("Resolver"))
        }
    }

    // MARK: - Servers

    @ViewBuilder
    private var serversSection: some View {
        ForEach($dns.servers) { $server in
            if server.kind != .local && server.kind != .fakeip {
                Section {
                    serverRows($server)
                } header: {
                    serverHeader($server)
                }
            }
        }
        Section {
            Button {
                dns.servers.append(DNSServerEntry(tag: uniqueTag(), kind: .https,
                                                  server: "", path: "/dns-query"))
                onChange()
            } label: {
                Label(loc("Add resolver"), systemImage: "plus")
            }
            .buttonStyle(.borderless)
        }
    }

    private func serverHeader(_ server: Binding<DNSServerEntry>) -> some View {
        let id = server.wrappedValue.id
        let isBuiltin = DNSEditor.builtinTags.contains(server.wrappedValue.tag)
        return HStack(spacing: 6) {
            Image(systemName: "globe").foregroundStyle(.secondary)
            Text(server.wrappedValue.tag.isEmpty
                 ? loc("Resolver") : server.wrappedValue.tag)
            Spacer()
            if !isBuiltin {
                Button(role: .destructive) {
                    dns.servers.removeAll { $0.id == id }
                    onChange()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(loc("Remove"))
            }
        }
    }

    private static let supportedKinds: [DNSServerEntry.Kind] = [
        .https, .h3, .tls, .quic, .udp, .tcp
    ]

    @ViewBuilder
    private func serverRows(_ server: Binding<DNSServerEntry>) -> some View {
        let kind = server.wrappedValue.kind
        let isBuiltin = DNSEditor.builtinTags.contains(server.wrappedValue.tag)

        LabeledContent(loc("Name")) {
            TextField("", text: server.tag)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
                .disabled(isBuiltin)
                .onChange(of: server.wrappedValue.tag) { _, _ in onChange() }
        }

        Picker(loc("Protocol"), selection: server.kind) {
            ForEach(Self.supportedKinds) { k in
                Text(loc(k.title)).tag(k)
            }
        }
        .onChange(of: server.wrappedValue.kind) { _, _ in onChange() }

        if kind.needsServer {
            LabeledContent(loc("Host or IP")) {
                TextField("1.1.1.1", text: server.server)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 240)
                    .onChange(of: server.wrappedValue.server) { _, _ in onChange() }
            }
            if kind.needsPath {
                LabeledContent(loc("Path")) {
                    TextField("/dns-query", text: server.path)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 160)
                        .onChange(of: server.wrappedValue.path) { _, _ in onChange() }
                }
            }
        }
    }

    // MARK: - Helpers

    private static let builtinTags: Set<String> = [
        DNSSettings.Builtin.remote,
        DNSSettings.Builtin.local,
        DNSSettings.Builtin.bootstrap,
        DNSSettings.Builtin.fakeIP
    ]

    private func uniqueTag() -> String {
        var index = 1
        while dns.servers.contains(where: { $0.tag == "dns-\(index)" }) { index += 1 }
        return "dns-\(index)"
    }
}
