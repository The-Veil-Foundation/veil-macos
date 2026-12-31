import SwiftUI
import AppKit

/// Picks applications for a rule, with search.
///
/// Embedded inline inside `RuleEditorSheet` (never a nested modal sheet).
/// A rule matches on the *executable* name, which is frequently not the name
/// on the icon — Visual Studio Code runs as `Electron`, Safari's networking
/// happens in `com.apple.WebKit.Networking`. Typing that from memory is how
/// rules end up silently matching nothing, so the picker shows both and writes
/// the right one.
struct ProcessPickerSheet: View {
    /// Executable names already on the rule.
    @Binding var selection: [String]
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(Loc.self) private var loc

    @State private var catalog = ProcessCatalog.shared
    @State private var query = ""
    @State private var scope: Scope = .all
    @State private var chosen: Set<String> = []

    private enum Scope: Hashable { case all, running, picked }

    private var results: [ProcessEntry] {
        let base = catalog.search(query)
        switch scope {
        case .all:     return base
        case .running: return base.filter(\.isRunning)
        case .picked:  return base.filter { chosen.contains($0.executableName) }
        }
    }

    private func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.35)
            list
            Divider().opacity(0.35)
            footer
        }
        .frame(height: 500)
        .task {
            chosen = Set(selection)
            await catalog.reload()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { close() } label: {
                    Label(loc("Back"), systemImage: "chevron.left")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer()
                Text(loc("Choose applications"))
                    .font(.headline)
                Spacer()
                // Reserve symmetric space so the title stays centered.
                if catalog.isLoading {
                    ProgressView().controlSize(.small).frame(width: 48, alignment: .trailing)
                } else {
                    Color.clear.frame(width: 48, height: 1)
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField(loc("Search by name, executable or bundle id"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(loc("Clear"))
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(0.055), in: Capsule())

                GlassSegmentedControl(
                    selection: $scope,
                    options: [
                        .init(value: Scope.all, title: loc("All")),
                        .init(value: Scope.running, title: loc("Running")),
                        .init(value: Scope.picked, title: loc("Selected"))
                    ],
                    compact: true
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var list: some View {
        if catalog.isLoading && results.isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.regular)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.isEmpty {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(results) { entry in
                    row(entry)
                }
            }
            .listStyle(.inset)
            .amoledScrollBackground()
            .alternatingRowBackgrounds(.enabled)
        }
    }

    /// One native checkbox per application — full row clickable, with icon and
    /// executable visible so the value written into the rule is always clear.
    private func row(_ entry: ProcessEntry) -> some View {
        Toggle(isOn: Binding(
            get: { chosen.contains(entry.executableName) },
            set: { on in
                if on { chosen.insert(entry.executableName) }
                else { chosen.remove(entry.executableName) }
            }
        )) {
            HStack(spacing: 10) {
                icon(for: entry)
                    .resizable().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(entry.displayName).lineLimit(1)
                        if entry.isRunning {
                            Circle().fill(VeilColors.connected).frame(width: 5, height: 5)
                                .help(loc("Running"))
                        }
                    }
                    // Only worth the line when it is not the same word twice.
                    if entry.nameDiffersFromExecutable {
                        Text(entry.executableName)
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 2)
    }

    private func icon(for entry: ProcessEntry) -> Image {
        let path = entry.bundlePath ?? entry.executablePath
        if FileManager.default.fileExists(atPath: path) {
            return Image(nsImage: NSWorkspace.shared.icon(forFile: path))
        }
        return Image(nsImage: NSWorkspace.shared.icon(for: .unixExecutable))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(chosen.isEmpty
                 ? loc("Nothing selected")
                 : "\(loc("Selected")): \(chosen.count)")
                .font(.caption).foregroundStyle(.secondary)
            if !chosen.isEmpty {
                Button(loc("Clear")) { chosen.removeAll() }
                    .buttonStyle(.link).font(.caption)
            }
            Spacer()
            Button(loc("Cancel")) { close() }
                .buttonBorderShape(.capsule)
                .glassButton()
            Button(loc("Done")) {
                selection = chosen.sorted()
                close()
            }
            .buttonBorderShape(.capsule)
            .glassProminentButton()
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
