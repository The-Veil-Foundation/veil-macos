import SwiftUI

/// The header of a subscription's section: what the source is called, what it
/// has left, and everything that can be done to the source itself — collapse,
/// pin, reorder, refresh, remove.
struct SubscriptionHeader: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(PingTester.self) private var pinger
    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact

    let subscription: Subscription
    /// How many of its servers the current filter left visible.
    var count: Int
    /// Fastest measured latency among visible servers in this subscription.
    var bestLatency: Int? = nil

    @State private var isHovered = false
    @State private var isRefreshing = false
    @State private var isMenuHovered = false
    @State private var noteExpanded = false
    @State private var isNoteHovered = false
    @State private var isDropTargeted = false

    private var isPinned: Bool { subscription.pinned == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Title row: chevron, name, count, and right-aligned actions on one
            // stable baseline so hovering never reflows the note below.
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(subscription.isCollapsed ? 0 : 90))
                    .animation(.snappy(duration: 0.18), value: subscription.isCollapsed)
                    .frame(width: 14)

                HStack(spacing: 6) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .help(loc("Pinned to the top of the list"))
                    }
                    Text(subscription.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: "\(count)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    if subscription.isCollapsed, let best = bestLatency {
                        Text(verbatim: "\(best) ms")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help(loc("Fastest server in this group"))
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    if !subscription.isManual {
                        HeaderIconButton(
                            systemImage: "arrow.clockwise",
                            title: loc("Refresh now"),
                            isBusy: isRefreshing
                        ) {
                            Task {
                                isRefreshing = true
                                await SubscriptionService.refresh(subscription, into: store)
                                isRefreshing = false
                            }
                        }
                        .opacity(isHovered || isRefreshing ? 1 : 0)
                        .allowsHitTesting(isHovered || isRefreshing)
                    }
                    HeaderIconButton(
                        systemImage: "speedometer",
                        title: loc("Test ping (group)")
                    ) {
                        pinger.test(subscription.servers, tunActive: tunActive)
                    }
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)

                    menu
                }
                .animation(.easeOut(duration: 0.15), value: isHovered)
            }

            if let note = subscription.note, !note.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        noteExpanded.toggle()
                    }
                } label: {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(isNoteHovered ? Color.primary.opacity(0.82) : Color.secondary)
                        .lineLimit(noteExpanded ? nil : (compact ? 1 : 2))
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isNoteHovered = $0 }
                .help(note)
                .padding(.leading, compact ? 0 : 22)
            }

            trafficLine
                .padding(.leading, compact ? 0 : 22)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            withAnimation(.snappy(duration: 0.2)) {
                store.toggleCollapsed(id: subscription.id)
            }
        }
        .background(isDropTargeted ? Color.accentColor.opacity(0.08) : .clear)
        .overlay(alignment: .top) {
            if isDropTargeted {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2.5)
                    .padding(.horizontal, 10)
                    .padding(.top, 1)
                    .allowsHitTesting(false)
            }
        }
        // Sources are dragged by their header, which is the only part of a
        // section that is always on screen.
        .draggable(subscription.id.uuidString) {
            HStack(spacing: 8) {
                Image(systemName: subscription.isManual ? "tray" : "square.stack.3d.up")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(subscription.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(verbatim: "\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 0.75)
            )
        }
        .dropDestination(for: String.self) { items, _ in
            withAnimation(.snappy(duration: 0.2)) {
                move(items.compactMap(UUID.init(uuidString:)))
            }
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.12)) {
                isDropTargeted = targeted
            }
        }
    }

    private var menu: some View {
        Menu {
            Button {
                pinger.test(subscription.servers, tunActive: tunActive)
            } label: {
                Label(loc("Test ping (group)"), systemImage: "bolt.horizontal")
            }
            Button {
                if pinger.isDetectingCountries {
                    pinger.cancelCountryDetection()
                } else {
                    pinger.detectCountries(subscription.servers, tunActive: tunActive) { detected in
                        store.recordExitCountries(detected)
                    }
                }
            } label: {
                Label(pinger.isDetectingCountries
                      ? loc("Stop checking exit countries")
                      : loc("Check exit countries"),
                      systemImage: "globe")
            }
            .disabled(subscription.servers.isEmpty)
            Button {
                store.toggleCollapsed(id: subscription.id)
            } label: {
                Label(subscription.isCollapsed ? loc("Expand") : loc("Collapse"),
                      systemImage: subscription.isCollapsed ? "chevron.down" : "chevron.right")
            }
            Button {
                store.togglePinned(subscriptionID: subscription.id)
            } label: {
                Label(isPinned ? loc("Unpin") : loc("Pin"),
                      systemImage: isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button {
                moveBy(-1)
            } label: {
                Label(loc("Move up"), systemImage: "arrow.up")
            }
            .disabled(index == 0)
            Button {
                moveBy(1)
            } label: {
                Label(loc("Move down"), systemImage: "arrow.down")
            }
            .disabled(index == store.subscriptions.count - 1)
            if !subscription.isManual {
                Divider()
                Button {
                    Task { await SubscriptionService.refresh(subscription, into: store) }
                } label: {
                    Label(loc("Refresh now"), systemImage: "arrow.clockwise")
                }
                Toggle(loc("Auto-update"), isOn: Binding(
                    get: { subscription.autoUpdate },
                    set: { store.setAutoUpdate($0, id: subscription.id) }
                ))
                Divider()
                RemoveSubscriptionButton(id: subscription.id)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isMenuHovered ? .primary : .secondary)
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isMenuHovered ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isMenuHovered = $0 }
    }

    // MARK: - Order

    private var index: Int {
        store.subscriptions.firstIndex { $0.id == subscription.id } ?? 0
    }

    private func moveBy(_ delta: Int) {
        let target = index + delta
        guard store.subscriptions.indices.contains(target) else { return }
        // `move(fromOffsets:toOffset:)` counts the destination before the
        // removal, so moving down is one further than it looks.
        store.moveSubscriptions(fromOffsets: IndexSet(integer: index),
                                toOffset: delta > 0 ? target + 1 : target)
    }

    private func move(_ dragged: [UUID]) -> Bool {
        guard let from = dragged.first,
              from != subscription.id,
              let source = store.subscriptions.firstIndex(where: { $0.id == from }) else {
            return false
        }
        let destination = index
        store.moveSubscriptions(fromOffsets: IndexSet(integer: source),
                                toOffset: source < destination ? destination + 1 : destination)
        return true
    }

    private var tunActive: Bool {
        connection.tunActive
    }

    // MARK: - Traffic

    @ViewBuilder
    private var trafficLine: some View {
        if let used = subscription.usedBytes {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    // An uncapped plan gets the amount used and nothing else:
                    // there is no denominator, so there is no ratio to draw.
                    if subscription.isUnlimitedTraffic || subscription.totalBytes == nil {
                        Text(verbatim: ByteFormat.string(used))
                        Text(loc("Unlimited"))
                            .foregroundStyle(.tertiary)
                    } else if let total = subscription.totalBytes {
                        Text(verbatim: "\(ByteFormat.string(used)) / \(ByteFormat.string(total))")
                    }
                    if let exp = subscription.expiresAt {
                        Text(verbatim: "· \(loc("until")) \(exp.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
                if let frac = subscription.usageFraction {
                    let clamped = min(max(frac, 0), 1)
                    let tint: Color = clamped > 0.92 ? .red : (clamped > 0.8 ? .orange : .accentColor)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(tint)
                                .frame(width: max(4, geo.size.width * clamped))
                        }
                    }
                    .frame(maxWidth: 200, maxHeight: 3.5)
                    .padding(.top, 1)
                }
            }
        } else if let exp = subscription.expiresAt {
            Text(verbatim: "\(loc("Expires")) \(exp.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Uniform `26×24` icon button for subscription header quick actions, matching
/// the ellipsis menu's exact footprint and hover pill.
private struct HeaderIconButton: View {
    let systemImage: String
    let title: String
    var isBusy: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHovered ? .primary : .secondary)
                }
            }
            .frame(width: 26, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

// The header menu and both source pickers present one dialog on the main
// window, so closing the menu never dismisses the confirmation.
extension EnvironmentValues {
    @Entry var subscriptionRemoval: Binding<UUID?> = .constant(nil)
}

struct RemoveSubscriptionButton: View {
    @Environment(\.subscriptionRemoval) private var removal
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc
    let id: UUID

    var body: some View {
        Button(role: .destructive) {
            removal.wrappedValue = id
        } label: {
            Label(loc("Remove"), systemImage: "trash")
        }
        .disabled(!store.canRemoveSubscription(id: id, protecting: connection.protectedServerIDs))
    }
}
