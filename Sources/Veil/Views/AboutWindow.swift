import SwiftUI
import AppKit

/// Minimal native-style macOS About window: seamless transparent titlebar,
/// close-only traffic lights, icon, name, version, and license line.
struct AboutWindow: View {
    @Environment(Loc.self) private var loc

    @State private var copiedVersion = false

    private var build: String {
        (Bundle.main.infoDictionary?["VeilGitCommit"] as? String)
            ?? (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
            ?? "—"
    }

    private var versionString: String {
        "\(AppVersion.current) (\(build))"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 68, height: 68)
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                .padding(.bottom, 4)

            Text(verbatim: "Veil")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            Button(action: copyVersion) {
                ZStack {
                    Text(verbatim: "\(loc("Version")) \(versionString)")
                        .opacity(copiedVersion ? 0 : 1)
                    Label(loc("Copied"), systemImage: "checkmark")
                        .foregroundStyle(VeilColors.connected)
                        .opacity(copiedVersion ? 1 : 0)
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.primary.opacity(0.85))
            }
            .buttonStyle(.plain)
            .help(copiedVersion ? loc("Copied") : loc("Copy"))

            VStack(spacing: 2) {
                Text(verbatim: "GNU GPL-3.0-or-later")
                Text(verbatim: "veil-core (GPL-3.0-or-later)")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            .foregroundStyle(.primary.opacity(0.85))
            .multilineTextAlignment(.center)

            Text(verbatim: "Copyright © 2026 The Veil Foundation")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(loc("Free software without warranty."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                Link(loc("License"),
                     destination: URL(string: "https://github.com/The-Veil-Foundation/veil-macos/blob/main/LICENSE")!)
                Link(loc("Third-party notices"),
                     destination: URL(string: "https://github.com/The-Veil-Foundation/veil-macos/blob/main/THIRD_PARTY_LICENSES.txt")!)
            }
            .font(.caption)

            HStack(spacing: 16) {
                Link(loc("Source on GitHub"),
                     destination: URL(string: "https://github.com/The-Veil-Foundation/veil-macos")!)
                Link(destination: URL(string: "https://github.com/The-Veil-Foundation/veil-core")!) {
                    Text(verbatim: "veil-core")
                }
            }
            .font(.caption)
        }
        .padding(.top, 28)
        .padding(.bottom, 22)
        .padding(.horizontal, 30)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .background(AboutWindowChrome())
    }

    private func copyVersion() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Veil \(versionString)", forType: .string)
        copiedVersion = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedVersion = false
        }
    }
}

/// Configures the hosting NSWindow to match the standard macOS About panel:
/// transparent frameless titlebar, close-only traffic lights, draggable body.
private struct AboutWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.styleMask.remove([.miniaturizable, .resizable])
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.isMovableByWindowBackground = true
    }
}
