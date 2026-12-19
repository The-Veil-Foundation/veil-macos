import AppKit
import SwiftUI

// MARK: - Compact window

/// Where the window turns narrow.
enum CompactLayout {
    /// Narrower than this and the header stacks, the toolbar drops its titles
    /// and the filter chips move into the view menu.
    static let threshold: CGFloat = 560
    static let minimumWidth: CGFloat = 360
}

extension EnvironmentValues {
    /// True while the main window is narrower than `CompactLayout.threshold`.
    @Entry var compactLayout: Bool = false
}

// MARK: - Window visibility observer

/// Reports whether the hosting `NSWindow` is currently visible on screen
/// (not closed, minimized, hidden via Cmd+H, on another Space, or occluded).
struct WindowVisibilityObserver: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
    }

    /// Follows the hosting window as SwiftUI moves or detaches this view.
    final class ObserverView: NSView {
        var onChange: ((Bool) -> Void)?
        nonisolated(unsafe) private var token: NSObjectProtocol?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let token {
                NotificationCenter.default.removeObserver(token)
                self.token = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token {
                NotificationCenter.default.removeObserver(token)
                self.token = nil
            }
            guard let window else {
                onChange?(false)
                return
            }
            onChange?(window.occlusionState.contains(.visible))
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    self?.onChange?(window?.occlusionState.contains(.visible) ?? false)
                }
            }
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}

// MARK: - Window drag area

/// Lets the user drag the window from any non-interactive region of the header,
/// and double-click to zoom/minimize according to system preference.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" {
                    window?.miniaturize(nil)
                } else if action == "Maximize" {
                    window?.zoom(nil)
                }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
