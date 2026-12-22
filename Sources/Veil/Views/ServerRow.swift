import SwiftUI

struct ServerRow: View {
    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact
    let server: ProxyConfig
    let isSelected: Bool
    let isActive: Bool
    let latency: Int??     // outer nil = untested; inner nil = unreachable
    let isTesting: Bool
    var pingMode: PingMode = .proxyGet
    /// What the user attached to this node, if anything.
    var annotation = NodeAnnotation()
    /// Whether the row also shows the tags read out of the node's own name.
    var autoTags = false
    /// True when this server is currently selected as the chain entry hop.
    var isChainEntry = false
    /// True while this server's real exit country is being probed.
    var isDetectingCountry = false
    /// Whether to display the measured exit country flag on the row.
    var showExitCountry = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.green.opacity(0.28))
                        .frame(width: 12, height: 12)
                }
                Circle()
                    .fill(isActive ? Color.green : Color.secondary.opacity(0.32))
                    .frame(width: isActive ? 7 : 6, height: isActive ? 7 : 6)
            }
            .frame(width: 12)

            if annotation.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            let exitCode = showExitCountry ? annotation.exitCountry.flatMap(NodeFacets.normalizedCountryCode) : nil
            let exitFlag = exitCode.map(NodeFacets.flag(for:)) ?? ""
            let nameHasFlag = server.name.unicodeScalars.filter { (0x1F1E6...0x1F1FF).contains($0.value) }.count >= 2

            if !exitFlag.isEmpty, !nameHasFlag {
                Text(exitFlag)
                    .font(.system(size: 13))
                    .help(Text("\(NodeFacets.countryName(for: exitCode!)) (\(exitCode!))"))
            } else if showExitCountry, isDetectingCountry, !nameHasFlag {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
                    .frame(width: 14, height: 14)
                    .help(loc("Checking exit countries…"))
            }

            Text(server.name)
                .font(.system(size: 13, weight: isActive || isSelected ? .medium : .regular))
                .foregroundStyle(annotation.hidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .truncationMode(.tail)
                .layoutPriority(1)

            if !exitFlag.isEmpty, nameHasFlag, !server.name.contains(exitFlag), let exitCode {
                Text("→ \(exitFlag)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .help(Text("\(NodeFacets.countryName(for: exitCode)) (\(exitCode))"))
            }

            // The user's own labels are drawn in the accent colour; the ones
            // read out of the name are plainer, because they are a reading
            // rather than a decision. Only the first few fit on a row, and in
            // compact mode they stay hidden so the server name stays readable.
            if !compact {
                ForEach(Array(AutoTags.all(for: server, annotation: annotation,
                                           derived: autoTags).prefix(3)),
                        id: \.self) { tag in
                    let isOwn = annotation.tags.contains(tag)
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isOwn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                        .background(Capsule().fill(isOwn
                                                   ? Color.accentColor.opacity(0.16)
                                                   : Color.primary.opacity(0.06)))
                }
            }
            if isChainEntry {
                Text(loc("Entry"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            if server.isBalancer {
                Text(verbatim: "\((server.alternates?.count ?? 0) + 1)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Spacer(minLength: 8)
            let hasTarget = server.hasProbeTarget
            if hasTarget {
                latencyBadge
                    .frame(minWidth: 50, alignment: .trailing)
            }
            // The panel's own line about the server replaces the protocol
            // name, as it does in the clients Remnawave wrote it for.
            if !compact {
                if let description = server.serverDescription {
                    Text(description)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .help(Text(verbatim: hasTarget ? "\(description) · \(server.proto.rawValue.uppercased())" : description))
                } else if hasTarget {
                    Text(server.proto.rawValue.uppercased())
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(minWidth: 68)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
            if isActive {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
        // Wrapping badges changes row heights and shifts the lazy list's
        // estimated scroll position while the window is being resized.
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(rowBackground)
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 6)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isActive {
            return Color.green.opacity(isHovered ? 0.16 : 0.11)
        }
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.19 : 0.14)
        }
        return isHovered ? Color.primary.opacity(0.055) : .clear
    }

    @ViewBuilder
    private var latencyBadge: some View {
        if isTesting {
            ProgressView().controlSize(.mini)
        } else if let outer = latency {
            if let ms = outer {
                Text(verbatim: "\(ms) ms")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(latencyColor(ms))
            } else {
                Text(loc("timeout"))
                    .font(.caption2).foregroundStyle(.red)
            }
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        switch pingMode.latencyBand(for: ms) {
        case .fast:     return .green
        case .moderate: return .orange
        case .slow:     return .red
        }
    }
}
