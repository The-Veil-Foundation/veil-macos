import AppKit
import SwiftUI

private struct SegmentFrameKey<Value: Hashable>: PreferenceKey {
    static var defaultValue: [Value: CGRect] { [:] }
    static func reduce(value: inout [Value: CGRect], nextValue: () -> [Value: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Capsule segmented selector with a single persistent, draggable Liquid Glass
/// pill on macOS 26+ (and an elevated capsule fallback on macOS 14–15).
///
/// Pressing and holding expands the glass lens and lets you drag smoothly
/// across options with trackpad alignment haptics; releasing snaps into place.
struct GlassSegmentedControl<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }

    @Binding var selection: Value
    let options: [Option]
    var compact: Bool = false

    @Environment(\.isEnabled) private var isEnabled

    @State private var frames: [Value: CGRect] = [:]
    @State private var hovered: Value?
    @State private var dragLocationX: CGFloat?
    @State private var dragTarget: Value?

    private let coordSpace = "GlassSegmentedTrack"

    private var isPressing: Bool { dragLocationX != nil }

    private var activeValue: Value {
        dragTarget ?? selection
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Layer 0: single persistent sliding Liquid Glass lens.
            if let thumbRect = currentThumbRect {
                glassLayer {
                    thumbView
                        .frame(width: thumbRect.width, height: thumbRect.height)
                        .scaleEffect(x: isPressing ? 1.07 : 1.0,
                                     y: isPressing ? 1.18 : 1.0)
                        .shadow(color: .black.opacity(isPressing ? 0.22 : 0.06),
                                radius: isPressing ? 8 : 2,
                                y: isPressing ? 3 : 1)
                        .offset(x: thumbRect.minX, y: thumbRect.minY)
                        .animation(
                            isPressing
                                ? .interactiveSpring(duration: 0.24, extraBounce: 0.06)
                                : .spring(duration: 0.44, bounce: 0.18),
                            value: thumbRect
                        )
                        .animation(.spring(duration: 0.30, bounce: 0.22), value: isPressing)
                }
                .allowsHitTesting(false)
                .zIndex(0)
            }

            // Layer 1: stable, non-selectable text labels above the glass so
            // AppKit never shows an I-beam cursor or doubles glyphs on switch.
            HStack(spacing: 2) {
                ForEach(options) { option in
                    let isActive = activeValue == option.value
                    Text(verbatim: option.title)
                        .font(compact ? .caption : .callout)
                        .foregroundStyle(isActive || hovered == option.value ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 9 : 11)
                        .padding(.vertical, compact ? 4 : 5)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: SegmentFrameKey<Value>.self,
                                    value: [option.value: proxy.frame(in: .named(coordSpace))]
                                )
                            }
                        )
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            .textSelection(.disabled)
            .allowsHitTesting(false)
            .zIndex(1)
        }
        .contentShape(Capsule(style: .continuous))
        .onContinuousHover(coordinateSpace: .named(coordSpace)) { phase in
            guard isEnabled else { hovered = nil; return }
            switch phase {
            case .active(let location):
                hovered = optionAt(x: location.x)
            case .ended:
                hovered = nil
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordSpace))
                .onChanged { value in
                    guard isEnabled else { return }
                    dragLocationX = value.location.x
                    if let hit = optionAt(x: value.location.x), hit != dragTarget {
                        if dragTarget != nil {
                            NSHapticFeedbackManager.defaultPerformer.perform(
                                .alignment, performanceTime: .now
                            )
                        }
                        dragTarget = hit
                    }
                }
                .onEnded { value in
                    guard isEnabled else { return }
                    let finalTarget = optionAt(x: value.location.x) ?? dragTarget
                    dragLocationX = nil
                    dragTarget = nil
                    if let finalTarget, finalTarget != selection {
                        selection = finalTarget
                    }
                }
        )
        .coordinateSpace(name: coordSpace)
        .onPreferenceChange(SegmentFrameKey<Value>.self) { newFrames in
            frames = newFrames
        }
        .padding(2.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .opacity(isEnabled ? 1 : 0.5)
        .fixedSize()
    }

    private var currentThumbRect: CGRect? {
        guard let targetRect = frames[activeValue] else { return nil }
        guard let dragX = dragLocationX else { return targetRect }

        let minX = frames.values.map(\.minX).min() ?? 0
        let maxX = (frames.values.map(\.maxX).max() ?? targetRect.maxX) - targetRect.width
        let clampedX = min(max(dragX - targetRect.width / 2, minX), max(minX, maxX))
        return CGRect(x: clampedX, y: targetRect.minY, width: targetRect.width, height: targetRect.height)
    }

    private func optionAt(x: CGFloat) -> Value? {
        if let exact = options.first(where: { opt in
            guard let r = frames[opt.value] else { return false }
            return x >= r.minX && x <= r.maxX
        }) {
            return exact.value
        }
        return options.min { a, b in
            let ax = frames[a.value]?.midX ?? .infinity
            let bx = frames[b.value]?.midX ?? .infinity
            return abs(ax - x) < abs(bx - x)
        }?.value
    }

    @ViewBuilder
    private var thumbView: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.14))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )
        }
    }

    @ViewBuilder
    private func glassLayer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { content() }
        } else {
            content()
        }
    }
}
