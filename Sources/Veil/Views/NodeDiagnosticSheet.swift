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
    @State private var phase: String?
    @State private var phaseFraction: Double = 0
    @State private var speedServer: String?
    @State private var livePing: Double?
    @State private var liveDownload: Double?
    @State private var liveUpload: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.speed ? loc("Speed test") : loc("Check exit country"),
                  systemImage: request.speed ? "speedometer" : "globe")
                .font(.headline)
            Text(verbatim: request.server.name).foregroundStyle(.secondary).lineLimit(2)

            if let speedServer {
                LabeledContent(loc("Server"), value: speedServer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !finished {
                if request.speed {
                    speedProgressView
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if let code = result?.country {
                LabeledContent(loc("Country"), value: NodeFacets.flag(for: code) + " " + NodeFacets.countryName(for: code, locale: locale))
            } else if let speed = result?.report {
                LabeledContent(loc("Ping"), value: ms(speed.ping))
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
        .frame(width: 360)
        .task { await measure() }
    }

    @ViewBuilder
    private var speedProgressView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(phaseTitle)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if phase != nil && phase != "servers" {
                    Text(verbatim: "\(Int((overallProgress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if phase == nil || phase == "servers" {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView(value: overallProgress, total: 1)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: .infinity)
            }

            if let livePing {
                LabeledContent(loc("Ping"), value: ms(livePing))
                    .font(.callout.monospacedDigit())
            }
            if let liveDownload {
                LabeledContent(loc("Download"), value: rate(liveDownload))
                    .font(.callout.monospacedDigit())
            }
            if let liveUpload {
                LabeledContent(loc("Upload"), value: rate(liveUpload))
                    .font(.callout.monospacedDigit())
            }
        }
    }

    private var phaseTitle: String {
        switch phase {
        case "ping":     return loc("Ping")
        case "download": return loc("Download")
        case "upload":   return loc("Upload")
        default:         return loc("Finding server…")
        }
    }

    private var overallProgress: Double {
        let clamped = min(max(phaseFraction, 0), 1)
        switch phase {
        case "ping":     return 0.10 + clamped * 0.15
        case "download": return 0.25 + clamped * 0.375
        case "upload":   return 0.625 + clamped * 0.375
        default:         return 0.05
        }
    }

    private func ms(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " ms"
    }

    private func rate(_ bps: Double) -> String {
        (bps / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " Mbps"
    }

    private func applyUpdate(_ update: ProxyProbe.Measurement) {
        if let server = update.server {
            let parts = [server.sponsor, server.name, server.country]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parts.isEmpty {
                speedServer = parts.joined(separator: " · ")
            }
        }
        if let p = update.phase {
            phase = p
            phaseFraction = update.fraction ?? 0
            if let value = update.value, value > 0 {
                switch p {
                case "ping":     livePing = value
                case "download": liveDownload = value
                case "upload":   liveUpload = value
                default:         break
                }
            }
        }
    }

    private func measure() async {
        let dial = VeilCoreProfileBuilder.dialContext(settings: store.settings, allServers: store.allServers)
        let measurement = await ProxyProbe.diagnose(
            request.server,
            speed: request.speed,
            tunActive: connection.tunActive,
            dial: dial
        ) { update in
            await MainActor.run {
                self.applyUpdate(update)
            }
        }
        guard !Task.isCancelled else { return }
        result = measurement
        finished = true
        if let code = measurement?.country { store.recordExitCountry(code, for: request.server) }
    }
}
