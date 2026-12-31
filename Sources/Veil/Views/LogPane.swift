import AppKit
import SwiftUI

/// The log pane, fed from the connection.
///
/// Also tells the connection when it is on screen: in TUN mode the core's log
/// lives with the root helper and is fetched over XPC, which is only worth
/// doing while someone is reading it.
struct ConnectionLogPane: View {
    @Environment(ConnectionManager.self) private var connection
    @Environment(ServerStore.self) private var store
    var maxHeight: Double = 520

    var body: some View {
        LogPane(text: connection.logs,
                height: store.settings.logPaneHeight,
                maxHeight: maxHeight,
                onHeightCommit: { height in
                    store.settings.logPaneHeight = height
                    store.save()
                })
    }
}

struct LogPane: View {
    @Environment(Loc.self) private var loc
    let text: String
    let height: Double
    var maxHeight: Double = 520
    var onHeightCommit: ((Double) -> Void)? = nil
    @GestureState private var dragOffset: CGFloat = 0

    private func clamped(_ proposed: Double) -> Double {
        min(AppSettings.clampedLogHeight(proposed), max(96, maxHeight))
    }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            LogPaneContent(text: text).equatable()
        }
        .logPaneBackground()
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(height: clamped(height - Double(dragOffset)))
    }

    private var grabber: some View {
        Capsule()
            .fill(Color.secondary.opacity(dragOffset == 0 ? 0.28 : 0.6))
            .frame(width: 34, height: 3.5)
            .frame(maxWidth: .infinity)
            .padding(.top, 5)
            .padding(.bottom, 3)
            .contentShape(Rectangle())
            .gesture(
                // The grabber moves with the pane, so its own coordinates
                // cannot measure how far the pointer has moved.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragOffset) { value, offset, _ in
                        offset = value.translation.height
                    }
                    .onEnded { value in
                        onHeightCommit?(clamped(height - Double(value.translation.height)))
                    }
            )
            .background { ResizeCursor().allowsHitTesting(false) }
            .help(loc("Drag to resize"))
    }
}

/// AppKit removes the cursor rect with the view, even when the pointer
/// never exits the grabber before its window or log pane disappears.
private struct ResizeCursor: NSViewRepresentable {
    /// Installs the resize cursor only over the grabber.
    final class CursorView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }
    }

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ nsView: CursorView, context: Context) {}
}

/// Keeps the text view stable when unrelated connection state changes.
private struct LogPaneContent: View, Equatable {
    @Environment(ConnectionManager.self) private var connection

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }

    @Environment(Loc.self) private var loc
    @Environment(\.compactLayout) private var compact
    let text: String

    /// What is typed in the search box, and the severity floor.
    @State private var query = ""
    @State private var minimum: LogLevel = .none
    private var shown: String {
        LogFilter.apply(text, query: query, minimum: minimum)
    }

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || minimum != .none
    }

    /// Lines in `text`, counted without splitting it into a copy of itself.
    private func count(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let newlines = text.utf8.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return text.utf8.last == UInt8(ascii: "\n") ? newlines : newlines + 1
    }

    var body: some View {
        let body = shown
        return VStack(spacing: 0) {
            // Header toolbar: one row in wide mode, two compact rows in narrow mode.
            Group {
                if compact {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            logTitle(shownBody: body)
                            Spacer(minLength: 4)
                            logActions(shownBody: body)
                        }
                        HStack(spacing: 6) {
                            filterField
                                .frame(maxWidth: .infinity)
                            levelPicker
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        logTitle(shownBody: body)
                        Spacer(minLength: 6)
                        filterField
                            .frame(width: 146)
                        levelPicker
                        logActions(shownBody: body)
                    }
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, 6)
            .logHeaderBackground()

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)

            // Scrollable monospaced body. An AppKit text view rather than a
            // SwiftUI `Text`: the log is thousands of lines, and `Text` laid
            // all of them out again — and animated a scroll — on every flush.
            LogTextView(text: body.isEmpty
                        ? (isFiltering ? loc("Nothing matches this filter.")
                                       : loc("No logs yet."))
                        : body,
                        isPlaceholder: body.isEmpty)
        }
    }

    @ViewBuilder
    private func logTitle(shownBody: String) -> some View {
        Image(systemName: "terminal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
        Text(loc("Logs"))
            .font(.system(size: 12, weight: .semibold))
        // While a filter is on, both numbers: how much is on screen
        // and how much the core actually wrote.
        Text(verbatim: isFiltering ? "\(count(shownBody))/\(count(text))"
                                   : "\(count(text))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.tertiary)
    }

    private var filterField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(loc("Filter"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc("Clear"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var levelPicker: some View {
        Picker(selection: $minimum) {
            Text(loc("All levels")).tag(LogLevel.none)
            ForEach(LogLevel.allCases.filter { $0 != .none }) { level in
                Text(loc(level.title)).tag(level)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .pickerStyle(.menu).labelsHidden().controlSize(.small)
        .frame(width: 96)
    }

    @ViewBuilder
    private func logActions(shownBody: String) -> some View {
        CopyDiagnosticsIconButton()
        LogCopyActions(shownBody: shownBody, isEmpty: text.isEmpty)
    }
}

/// Isolated log copy / clear actions so `LogPaneContent`'s `Equatable` stays
/// tied only to `text` while copy actions still observe `store` and `lastFailure`.
private struct LogCopyActions: View {
    @Environment(ServerStore.self) private var store
    @Environment(ConnectionManager.self) private var connection
    @Environment(Loc.self) private var loc

    let shownBody: String
    let isEmpty: Bool

    @State private var copied = false
    @State private var confirmClear = false
    @State private var isMenuHovered = false

    var body: some View {
        LogHeaderIconButton(
            systemImage: copied ? "checkmark" : "doc.on.doc",
            title: loc("Copy visible logs"),
            tint: copied ? VeilColors.connected : nil,
            isDisabled: shownBody.isEmpty
        ) {
            let secrets = Diagnostics.knownSecrets(store)
            let snapshot = shownBody
            Task {
                let redacted = await Task.detached(priority: .utility) {
                    Redaction.text(snapshot, knownSecrets: secrets)
                }.value
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(redacted, forType: .string) else { return }
                copied = true
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        }

        Menu {
            Button(loc("Copy raw logs")) {
                NSPasteboard.general.clearContents()
                _ = NSPasteboard.general.setString(shownBody, forType: .string)
            }
            .disabled(shownBody.isEmpty)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isMenuHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isMenuHovered ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isMenuHovered = $0 }
        .accessibilityLabel(loc("Copy raw logs"))

        LogHeaderIconButton(
            systemImage: "trash",
            title: connection.lastFailure != nil ? loc("Clear logs and diagnostics…") : loc("Clear logs"),
            isDisabled: isEmpty && connection.lastFailure == nil
        ) {
            if connection.lastFailure != nil {
                confirmClear = true
            } else {
                connection.clearLogs()
            }
        }
        .confirmationDialog(
            loc("Clear logs and diagnostics…"),
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button(loc("Clear logs"), role: .destructive) {
                connection.clearLogs()
            }
            Button(loc("Cancel"), role: .cancel) {}
        }
    }
}

private struct LogHeaderIconButton: View {
    let systemImage: String
    let title: String
    var tint: Color? = nil
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint ?? (isHovered ? Color.primary : Color.secondary))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered && !isDisabled ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Read-only, selectable, monospaced log text.
///
/// New output that extends what is already shown is appended rather than
/// replacing the whole text, which keeps a selection alive while the core is
/// still printing. It follows the end only when the reader was already there,
/// so scrolling back to read an error is not undone by the next line.
private struct LogTextView: NSViewRepresentable {
    let text: String
    var isPlaceholder = false

    final class Coordinator {
        var shown = ""
        var placeholder = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 6, height: 8)
            textView.isAutomaticLinkDetectionEnabled = false
            textView.layoutManager?.allowsNonContiguousLayout = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView,
              let storage = textView.textStorage else { return }
        let state = context.coordinator
        guard state.shown != text || state.placeholder != isPlaceholder else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: isPlaceholder ? NSColor.secondaryLabelColor : NSColor.labelColor
        ]
        let visible = scroll.contentView.bounds
        let wasAtBottom = visible.maxY >= textView.frame.height - 24

        if !isPlaceholder, !state.placeholder, !state.shown.isEmpty,
           text.utf8.starts(with: state.shown.utf8) {
            let added = String(decoding: text.utf8.dropFirst(state.shown.utf8.count), as: UTF8.self)
            storage.append(NSAttributedString(string: added, attributes: attributes))
        } else {
            storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
        state.shown = text
        state.placeholder = isPlaceholder
        if wasAtBottom { textView.scrollToEndOfDocument(nil) }
    }
}

private struct LogPaneBackgroundModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        if isAMOLED {
            content.background(Color(red: 0.03, green: 0.03, blue: 0.03))
        } else if #available(macOS 26.0, *) {
            content.background(.regularMaterial)
        } else {
            content.background(Color(nsColor: .textBackgroundColor))
        }
    }
}

private struct LogHeaderBackgroundModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        if isAMOLED {
            content.background(Color(red: 0.06, green: 0.06, blue: 0.06))
        } else if #available(macOS 26.0, *) {
            content.background(.thinMaterial)
        } else {
            content.background(Color.primary.opacity(0.05))
        }
    }
}

extension View {
    /// Glass material behind the log panel on macOS 26+, with a solid
    /// text-background fallback on earlier systems and near-black in AMOLED.
    func logPaneBackground() -> some View {
        modifier(LogPaneBackgroundModifier())
    }

    /// Slightly tinted header strip so the toolbar reads above the body.
    func logHeaderBackground() -> some View {
        modifier(LogHeaderBackgroundModifier())
    }
}
