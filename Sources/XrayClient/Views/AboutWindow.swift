import SwiftUI
import AppKit

/// The About box. Replaces the standard AppKit panel so the version, bundled
/// cores and links sit in one compact window matching the rest of the app.
struct AboutWindow: View {
    @Environment(Loc.self) private var loc

    @State private var copiedVersion = false
    @State private var singBoxVersion: String?
    @State private var xrayVersion: String?

    private var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "—"
    }

    private var versionString: String {
        "\(AppVersion.current) (\(build))"
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 80, height: 80)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)

                Text(verbatim: "Veil")
                    .font(.title2.weight(.semibold))

                Button(action: copyVersion) {
                    HStack(spacing: 5) {
                        Text(verbatim: "\(loc("Version")) \(versionString)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: copiedVersion ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(copiedVersion ? Color.green : Color.secondary.opacity(0.75))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .help(copiedVersion ? loc("Copied") : loc("Copy"))
            }

            if singBoxVersion != nil || xrayVersion != nil {
                VStack(spacing: 0) {
                    if let singBoxVersion {
                        infoRow("sing-box", value: singBoxVersion)
                    }
                    if singBoxVersion != nil && xrayVersion != nil {
                        Divider().opacity(0.35).padding(.horizontal, 12)
                    }
                    if let xrayVersion {
                        infoRow("Xray-core", value: xrayVersion)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                AboutLinkTile(
                    title: loc("GitHub"),
                    icon: "chevron.left.forwardslash.chevron.right",
                    url: "https://github.com/\(UpdateChecker.repository)"
                )
                AboutLinkTile(
                    title: loc("Changelog"),
                    icon: "doc.text",
                    url: "https://github.com/\(UpdateChecker.repository)/blob/main/CHANGELOG.md"
                )
                AboutLinkTile(
                    title: loc("Report an issue"),
                    icon: "ladybug",
                    url: "https://github.com/\(UpdateChecker.repository)/issues"
                )
                AboutLinkTile(
                    title: loc("Donate"),
                    icon: "heart",
                    url: "https://github.com/\(UpdateChecker.repository)/blob/main/README.md#why-there-is-no-ios-build-to-download-yet"
                )
            }

            Text(verbatim: "AGPLv3 · Xray-core · sing-box")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            let versions = await Task.detached(priority: .utility) {
                (
                    CoreBinary.locate(for: .singbox).flatMap { CoreBinary.version(at: $0) },
                    CoreBinary.locate(for: .xray).flatMap { CoreBinary.version(at: $0) }
                )
            }.value
            singBoxVersion = versions.0
            xrayVersion = versions.1
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value)
                .font(.caption.monospaced())
                .foregroundStyle(.primary.opacity(0.85))
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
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

private struct AboutLinkTile: View {
    let title: String
    let icon: String
    let url: String

    @State private var isHovered = false

    var body: some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.08 : 0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isHovered ? 0.14 : 0.08), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
