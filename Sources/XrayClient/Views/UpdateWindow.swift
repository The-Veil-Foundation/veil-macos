import SwiftUI
import AppKit

/// The window Veil shows when a newer release is published.
///
/// It is the whole update conversation in one place: what changed, whether to
/// take it now, and whether to keep asking. Nothing here downloads anything
/// until a button is pressed.
///
/// Each phase sizes its own window — the offer needs room for release notes,
/// while "you're up to date" is two lines and two buttons and looks abandoned
/// in a large frame. The scene is `.windowResizability(.contentSize)`, so the
/// frame set here is the window the user sees.
struct UpdateWindow: View {
    @Environment(UpdateChecker.self) private var updater
    @Environment(Loc.self) private var loc
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationTitle(windowTitle)
    }

    @ViewBuilder
    private var content: some View {
        switch updater.phase {
        case .available(let release):
            offer(release, staged: false)
        case .readyToInstall(let release):
            offer(release, staged: true)
        case .downloading(let progress):
            downloading(progress)
        case .checking:
            compact {
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text(loc("Checking for updates…")).font(.callout)
                }
            }
        case .upToDate:
            upToDate
        case .installFailed(let reason):
            compact {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.orange.opacity(0.14))
                                .frame(width: 40, height: 40)
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 19)).foregroundStyle(.orange)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(loc("Could not install the update")).font(.headline)
                            Text(String(format: loc("Veil is still running %@."),
                                        AppVersion.current))
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(reason)
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                    HStack(spacing: 8) {
                        Button(loc("Show Log")) {
                            NSWorkspace.shared.selectFile(
                                UpdateInstaller.logPath,
                                inFileViewerRootedAtPath: "")
                        }
                        .buttonBorderShape(.capsule)
                        .glassButton()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                        Button(loc("Close")) { close() }
                            .buttonBorderShape(.capsule)
                            .glassProminentButton()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(width: 400)
        case .failed(let message):
            compact {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.orange.opacity(0.14))
                                .frame(width: 40, height: 40)
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 19)).foregroundStyle(.orange)
                        }
                        Text(loc("Could not check for updates")).font(.headline)
                    }
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                    HStack(spacing: 8) {
                        Button(loc("Close")) { close() }
                            .buttonBorderShape(.capsule)
                            .glassButton()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                        Button(loc("Try again")) {
                            Task { await updater.check(userInitiated: true) }
                        }
                        .buttonBorderShape(.capsule)
                        .glassProminentButton()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(width: 360)
        case .idle:
            compact {
                VStack(spacing: 12) {
                    appIcon(size: 48)
                    Text(loc("No update in progress.")).font(.callout)
                        .foregroundStyle(.secondary)
                    Button(loc("Check now")) {
                        Task { await updater.check(userInitiated: true) }
                    }
                    .buttonBorderShape(.capsule)
                    .glassProminentButton()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: 300)
        }
    }

    private var windowTitle: String {
        switch updater.phase {
        case .downloading: return String(format: loc("Updating %@"), "Veil")
        default: return loc("Software Update")
        }
    }

    // MARK: - Nothing to do

    /// Icon, verdict, version, and a way to read what shipped before now.
    private var upToDate: some View {
        compact {
            VStack(spacing: 12) {
                appIcon(size: 60)
                Text(verbatim: "v\(AppVersion.current)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                VStack(spacing: 4) {
                    Text(loc("You're up to date!"))
                        .font(.headline)
                    Text(String(format: loc("Veil %@ is currently the newest version available."),
                                AppVersion.current))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 8) {
                    Button(loc("OK")) { close() }
                        .buttonBorderShape(.capsule)
                        .glassProminentButton()
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .frame(maxWidth: .infinity)
                    Button(loc("Version History")) {
                        NSWorkspace.shared.open(UpdateChecker.releasesURL)
                    }
                    .buttonBorderShape(.capsule)
                    .glassButton()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(width: 310)
    }

    // MARK: - The offer

    @ViewBuilder
    private func offer(_ release: UpdateChecker.Release, staged: Bool) -> some View {
        @Bindable var updater = updater
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                appIcon(size: 56)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(loc("A new version of Veil is available!"))
                            .font(.headline)
                        Text(verbatim: "\(AppVersion.current) → \(release.version)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    Text(verbatim: versionLine(release))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            notes(release)

            Toggle(loc("Automatically download and install updates in the future"),
                   isOn: $updater.automaticallyInstalls)
                .toggleStyle(.checkbox)
                .font(.callout)

            offerActions(staged: staged)
        }
        .padding(20)
        .frame(width: 560, height: 470)
    }

    @ViewBuilder
    private func offerActions(staged: Bool) -> some View {
        let row = HStack(spacing: 8) {
            Button(loc("Skip This Version")) {
                updater.skipPending(); close()
            }
            .buttonBorderShape(.capsule)
            .glassButton()
            Spacer()
            Button(loc("Remind Me Later")) {
                updater.remindLater(); close()
            }
            .buttonBorderShape(.capsule)
            .glassButton()
            Button(staged ? loc("Install and Restart") : loc("Install Update")) {
                if staged {
                    updater.install()
                } else {
                    Task { await updater.download() }
                }
            }
            .buttonBorderShape(.capsule)
            .glassProminentButton()
            .keyboardShortcut(.defaultAction)
        }
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 8) { row }
        } else {
            row
        }
    }

    private func versionLine(_ release: UpdateChecker.Release) -> String {
        let template = loc("Veil %@ is now available — you have %@. Would you like to download it now?")
        return String(format: template, release.version, AppVersion.current)
    }

    private func notes(_ release: UpdateChecker.Release) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "\(loc("What's New in Veil")) \(release.version)")
                    .font(.title3).bold()
                ReleaseNotesMarkdownView(
                    source: release.notes,
                    emptyFallback: loc("No release notes.")
                )
                Link(loc("View full changelog"), destination: release.pageURL)
                    .font(.callout)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .updateNotesBackground()
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    // MARK: - Download in progress

    /// Icon, bar, and how many megabytes of how many — a download with no
    /// numbers on it is indistinguishable from one that has stalled.
    private func downloading(_ progress: UpdateChecker.DownloadProgress) -> some View {
        compact {
            HStack(alignment: .top, spacing: 16) {
                appIcon(size: 52)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(loc("Downloading update…"))
                            .font(.headline)
                        Spacer()
                        if let fraction = progress.fraction {
                            Text(verbatim: "\(Int((fraction * 100).rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                    if let fraction = progress.fraction {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.09))
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: max(6, geo.size.width * min(max(fraction, 0), 1)))
                                    .animation(.easeOut(duration: 0.2), value: fraction)
                            }
                        }
                        .frame(height: 6)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(byteLine(progress))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            // A byte count that climbs says the transfer is
                            // alive; a rate says whether it is worth waiting
                            // for. The row is kept even while the rate is
                            // still unknown, so the dialog does not resize a
                            // second after it opens.
                            Text(rateLine(progress))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 16)
                        Button(loc("Cancel")) { updater.cancelDownload() }
                            .buttonBorderShape(.capsule)
                            .glassButton()
                            .controlSize(.large)
                    }
                }
            }
        }
        .frame(width: 470)
    }

    private func byteLine(_ progress: UpdateChecker.DownloadProgress) -> String {
        let received = progress.received.formatted(.byteCount(style: .file))
        guard progress.total > 0 else { return received }
        let total = progress.total.formatted(.byteCount(style: .file))
        return String(format: loc("%@ of %@"), received, total)
    }

    /// Speed, and how much longer at that speed. Empty — but present — until
    /// there have been enough readings to mean anything.
    private func rateLine(_ progress: UpdateChecker.DownloadProgress) -> String {
        guard let rate = progress.bytesPerSecond, rate > 0 else { return " " }
        let speed = Int64(rate).formatted(.byteCount(style: .file)) + "/s"
        guard let seconds = progress.secondsRemaining, seconds.isFinite else {
            return speed
        }
        let left = Duration.seconds(max(1, Int(seconds.rounded())))
            .formatted(.units(allowed: [.hours, .minutes, .seconds],
                              width: .narrow, maximumUnitCount: 2))
        return speed + " · " + String(format: loc("%@ left"), left)
    }

    // MARK: - Pieces

    private func appIcon(size: CGFloat) -> some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable().frame(width: size, height: size)
    }

    /// The small-dialog frame: content decides the height, padding is uniform.
    private func compact<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
    }

    private func close() {
        updater.dismiss()
        dismiss()
    }
}

private struct UpdateNotesBackgroundModifier: ViewModifier {
    @Environment(\.isAMOLED) private var isAMOLED

    func body(content: Content) -> some View {
        if isAMOLED {
            content.background(Color(red: 0.04, green: 0.04, blue: 0.04))
        } else if #available(macOS 26.0, *) {
            content.background(.regularMaterial)
        } else {
            content.background(Color(nsColor: .textBackgroundColor))
        }
    }
}

extension View {
    /// Material behind the release notes on macOS 26+, plain background before,
    /// and near-black in AMOLED mode.
    func updateNotesBackground() -> some View {
        modifier(UpdateNotesBackgroundModifier())
    }
}

// MARK: - Block-level release notes Markdown

/// Lightweight block parser for GitHub / CHANGELOG.md release notes.
///
/// SwiftUI's `AttributedString(markdown:)` only interprets inline syntax
/// (bold, italic, code spans, links) and leaves headings (`### Added`) and
/// bullet lists (`- ...`) as raw text. Splitting blocks first lets each
/// heading, wrapped list item, paragraph and fenced code block render with
/// proper hierarchy while keeping inline Markdown intact inside every block.
enum ReleaseNotesMarkdown {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case bullet(String)
        case paragraph(String)
        case codeBlock(String)
    }

    static func parse(_ source: String) -> [Block] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [Block] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
                continue
            }

            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            if let first = parseBullet(trimmed) {
                var parts = [first]
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty
                        || nextTrimmed.hasPrefix("```")
                        || parseHeading(nextTrimmed) != nil
                        || parseBullet(nextTrimmed) != nil {
                        break
                    }
                    parts.append(nextTrimmed)
                    i += 1
                }
                blocks.append(.bullet(parts.joined(separator: " ")))
                continue
            }

            var parts = [trimmed]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty
                    || nextTrimmed.hasPrefix("```")
                    || parseHeading(nextTrimmed) != nil
                    || parseBullet(nextTrimmed) != nil {
                    break
                }
                parts.append(nextTrimmed)
                i += 1
            }
            blocks.append(.paragraph(parts.joined(separator: " ")))
        }

        return blocks
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let after = trimmed.dropFirst(hashes.count)
        guard after.first == " " else { return nil }
        let title = after.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes.count, title)
    }

    private static func parseBullet(_ trimmed: String) -> String? {
        for marker in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(marker) {
                let content = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                return content.isEmpty ? nil : content
            }
        }
        return nil
    }
}

private struct ReleaseNotesMarkdownView: View {
    let source: String
    let emptyFallback: String

    private var blocks: [ReleaseNotesMarkdown.Block] {
        ReleaseNotesMarkdown.parse(source)
    }

    var body: some View {
        if blocks.isEmpty {
            Text(emptyFallback)
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                    blockView(block, isFirst: index == 0)
                }
            }
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func blockView(_ block: ReleaseNotesMarkdown.Block, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inlineMarkdown(text))
                .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.top, isFirst ? 2 : 8)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: "•")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(inlineMarkdown(text))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)
        case .paragraph(let text):
            Text(inlineMarkdown(text))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        case .codeBlock(let code):
            Text(verbatim: code)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options))
            ?? AttributedString(text)
    }
}
