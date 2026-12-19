import SwiftUI

struct CompactRuleRow: View {
    @Binding var rule: RoutingRule
    @Environment(Loc.self) private var loc

    let servers: [ProxyConfig]
    let groups: [ServerGroup]
    let targetUnreachable: Bool
    let isDropTargeted: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var titleText: String {
        let trimmed = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let first = matcherSummary.first { return first }
        return loc("Rule name")
    }

    private var matcherSummary: [String] {
        var out: [String] = []
        out.append(contentsOf: rule.processNames)
        out.append(contentsOf: rule.domains)
        out.append(contentsOf: rule.ips)
        if !rule.port.isEmpty { out.append(":\(rule.port)") }
        if !rule.network.isEmpty { out.append(rule.network.uppercased()) }
        out.append(contentsOf: rule.protocols)
        return out
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .onChange(of: rule.enabled) { _, _ in onToggle() }

            Text(titleText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(rule.enabled ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            // Up to two compact matcher chips so the user can scan what each
            // rule catches without opening it.
            let chips = matcherSummary
            let visibleChips = rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Array(chips.dropFirst().prefix(2))
                : Array(chips.prefix(2))
            let hiddenCount = max(0, chips.count - visibleChips.count - (rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0))

            ForEach(visibleChips, id: \.self) { chip in
                Text(verbatim: chip)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .lineLimit(1)
            }
            if hiddenCount > 0 {
                Text(verbatim: "+\(hiddenCount)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
            }

            Spacer(minLength: 6)

            if targetUnreachable {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(loc("This target is not built in the current setup, so the rule sends its traffic through the default proxy."))
            }

            RuleTargetBadge(target: rule.target, servers: servers, groups: groups)

            HStack(spacing: 2) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(loc("Edit"))

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(loc("Remove"))
            }
            .opacity(isHovered ? 1 : 0.35)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .opacity(rule.enabled ? 1 : 0.55)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.055) : .clear)
        )
        .overlay(alignment: .top) {
            if isDropTargeted {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onEdit)
        .onHover { isHovered = $0 }
    }
}

struct RuleTargetBadge: View {
    @Environment(Loc.self) private var loc
    let target: RuleTarget
    let servers: [ProxyConfig]
    let groups: [ServerGroup]

    private var color: Color {
        switch target {
        case .direct: return .green
        case .block:  return .red
        case .proxy, .server, .group: return .accentColor
        }
    }

    private var icon: String {
        switch target {
        case .direct: return "arrow.up.right"
        case .block:  return "hand.raised.fill"
        case .proxy:  return "bolt.fill"
        case .server: return "server.rack"
        case .group:  return "square.stack.3d.up"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(loc(target.title(servers: servers, groups: groups)))
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.5))
    }
}
