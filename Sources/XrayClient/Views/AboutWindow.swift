import SwiftUI
import AppKit

/// Compact macOS About window styled like the standard native About panel:
/// seamless transparent titlebar, close-only traffic lights, centered icon,
/// version, core info, and subtle links.
struct AboutWindow: View {
    @Environment(Loc.self) private var loc

    @State private var copiedVersion = false
    @State private var veilCoreVersion: String?

    private var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "—"
    }

    private var versionString: String {
        "\(AppVersion.current) (\(build))"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)

            Text(verbatim: "Veil")
                .font(.title2.weight(.bold))
                .padding(.top, 2)

            Button(action: copyVersion) {
                HStack(spacing: 4) {
                    Text(verbatim: "\(loc("Version")) \(versionString)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if copiedVersion {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(copiedVersion ? loc("Copied") : loc("Copy"))

            Text(verbatim: coreCredits)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            HStack(spacing: 6) {
                compactLink(loc("GitHub"), url: "https://github.com/\(UpdateChecker.repository)")
                dot
                compactLink(loc("Changelog"), url: "https://github.com/\(UpdateChecker.repository)/blob/main/CHANGELOG.md")
                dot
                compactLink(loc("Issues"), url: "https://github.com/\(UpdateChecker.repository)/issues")
                dot
                compactLink(loc("Donate"), url: "https://github.com/\(UpdateChecker.repository)/blob/main/README.md#why-there-is-no-ios-build-to-download-yet")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.top, 4)
        }
        .padding(.top, 28)
        .padding(.bottom, 22)
        .padding(.horizontal, 28)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .background(AboutWindowChrome())
        .task {
            veilCoreVersion = await Task.detached(priority: .utility) {
                CoreBinary.locate("veil-core").flatMap { CoreBinary.version(at: $0) }
            }.value
        }
    }

    private var coreCredits: String {
        if let v = veilCoreVersion {
            return "AGPLv3 · veil-core \(v)"
        }
        return "AGPLv3 · veil-core"
    }

    private var dot: some View {
        Text(verbatim: "·").foregroundStyle(.quaternary)
    }

    private func compactLink(_ title: String, url: String) -> some View {
        Link(title, destination: URL(string: url)!)
            .foregroundStyle(.secondary)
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
