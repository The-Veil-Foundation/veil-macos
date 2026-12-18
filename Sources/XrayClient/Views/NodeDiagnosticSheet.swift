import SwiftUI

struct NodeDiagnosticSheet: View {
    struct Request: Identifiable {
        let id = UUID()
        let server: ProxyConfig
        let speed: Bool
    }

    let request: Request
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(Loc.self) private var loc
    @Environment(ConnectionManager.self) private var connection
    @Environment(ServerStore.self) private var store
    @State private var result: ProxyProbe.Measurement?
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(request.speed ? loc("Speed test") : loc("Check exit country"),
                  systemImage: request.speed ? "speedometer" : "globe")
                .font(.headline)
            Text(verbatim: request.server.name).foregroundStyle(.secondary).lineLimit(2)
            if !finished {
                ProgressView().frame(maxWidth: .infinity)
            } else if let code = result?.country {
                LabeledContent(loc("Country"), value: NodeFacets.countryName(for: code, locale: locale))
            } else if let speed = result?.report {
                LabeledContent(loc("Ping"), value: speed.ping.formatted(.number.precision(.fractionLength(0))) + " ms")
                LabeledContent(loc("Download"), value: rate(speed.download))
                LabeledContent(loc("Upload"), value: rate(speed.upload))
            } else {
                Label(loc("Failed"), systemImage: "exclamationmark.triangle")
            }
            HStack {
                Spacer()
                Button(finished ? loc("Close") : loc("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 350)
        .task { await measure() }
    }

    private func rate(_ bps: Double) -> String {
        (bps / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbps"
    }

    private func measure() async {
        let measurement = await ProxyProbe.diagnose(request.server, speed: request.speed, tunActive: connection.tunActive)
        guard !Task.isCancelled else { return }
        result = measurement
        finished = true
        if let code = measurement?.country { store.recordExitCountry(code, for: request.server) }
    }
}
