import SwiftUI

struct CompactRuleRow: View {
    @Binding var rule: RoutingRule
    @Environment(Loc.self) private var loc

    let servers: [ProxyConfig]
    let groups: [ServerGroup]
    let isDropTargeted: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private struct MatcherChip: Hashable {
        let text: String
        let monospaced: Bool
    }

    private var titleText: String {
        let trimmed = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let first = matcherSummary.first { return first.text }
        return loc("Rule name")
    }

    private var matcherSummary: [MatcherChip] {
        var out: [MatcherChip] = []
        out.append(contentsOf: rule.processNames.map { MatcherChip(text: $0, monospaced: false) })
        out.append(contentsOf: rule.domains.map { MatcherChip(text: $0, monospaced: true) })
        out.append(contentsOf: rule.ips.map { MatcherChip(text: $0, monospaced: true) })
        if !rule.port.isEmpty { out.append(MatcherChip(text: ":\(rule.port)", monospaced: true)) }
        if !rule.network.isEmpty { out.append(MatcherChip(text: rule.network.uppercased(), monospaced: true)) }
        out.append(contentsOf: rule.protocols.map { MatcherChip(text: $0, monospaced: true) })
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
                Text(verbatim: chip.text)
                    .font(chip.monospaced ? .system(size: 10, design: .monospaced) : .system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .lineLimit(1)
            }
            if hiddenCount > 0 {
                Text(verbatim: "+\(hiddenCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 6)

            RuleTargetBadge(target: rule.target, servers: servers, groups: groups)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0.45)
            .help(loc("Remove"))

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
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

    private var isDefaultProxy: Bool {
        if case .proxy = target { return true }
        return false
    }

    private var color: Color {
        switch target {
        case .direct: return VeilColors.connected
        case .block:  return .red
        case .proxy:  return .secondary
        case .server, .group: return .accentColor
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
        .padding(.horizontal, isDefaultProxy ? 4 : 8)
        .padding(.vertical, 3)
        .background(isDefaultProxy ? Color.clear : color.opacity(0.14), in: Capsule())
    }
}
