import AppKit
import SwiftUI

/// One app and everything that belongs to it. Its size never changes, so nothing jumps while the files are found.
struct UninstallSheet: View {
    let uninstall: AppUninstall
    let knownSize: @MainActor (String) -> Int64?
    let onMoved: (Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if case .finished(let outcome) = uninstall.step {
                UninstallResult(uninstall: uninstall, outcome: outcome)
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .modifier(FooterShape())
            } else {
                header
                Divider()
                list
                Divider()
                footer
            }
        }
        .frame(width: 540, height: 480)
        .interactiveDismissDisabled(uninstall.step == .removing)
        .task { await uninstall.look(knownSize: knownSize) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            uninstall.refreshRunning()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            uninstall.refreshRunning()
        }
        .accessibilityIdentifier("uninstallSheet")
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: uninstall.app.path))
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Uninstall “\(uninstall.name)”?")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Group {
                    if uninstall.isRunning, uninstall.step != .removing {
                        Label("Quit “\(uninstall.name)” first. It is open right now.", systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityIdentifier("uninstallRunning")
                    } else {
                        Text("Checked items go to the Trash. You can put them back until you empty it.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(height: 84)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                UninstallAppRow(uninstall: uninstall)
                ForEach(uninstall.plainFiles) { UninstallFileRow(uninstall: uninstall, file: $0) }
                if uninstall.step == .looking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for its files…")
                    }
                    .modifier(QuietNote())
                } else if let copy = uninstall.otherCopy {
                    Text("Another copy is installed at \(copy), so its files stay.")
                        .modifier(QuietNote())
                } else if uninstall.files.isEmpty, uninstall.restricted.isEmpty {
                    Text("No other files found")
                        .modifier(QuietNote())
                }
                if !uninstall.personalFiles.isEmpty {
                    sectionHeader("Might hold your own work", note: "Look inside before you check these.")
                    ForEach(uninstall.personalFiles) { UninstallFileRow(uninstall: uninstall, file: $0) }
                }
                if !uninstall.restricted.isEmpty {
                    sectionHeader(
                        "Staying on your Mac",
                        note: "These need an administrator password, and DiskDial never asks for one."
                    )
                    ForEach(uninstall.restricted, id: \.self) { path in
                        UninstallRow(path: path, title: (path as NSString).lastPathComponent, detail: path, size: nil) {
                            UninstallLock()
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sectionHeader(_ title: LocalizedStringKey, note: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if uninstall.step == .removing {
                ProgressView().controlSize(.small)
                Text("Moving to the Trash…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(uninstall.step == .removing)
                .fixedSize()
            Button("Move \(ByteFormatter.formatFileSize(uninstall.selectedBytes)) to the Trash") {
                Task {
                    await uninstall.moveToTrash()
                    if case .finished(let outcome) = uninstall.step, !outcome.movedPaths.isEmpty {
                        onMoved(outcome.movedPaths)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .monospacedDigit()
            .disabled(!uninstall.canRemove)
            .fixedSize()
            .accessibilityIdentifier("uninstallMove")
        }
        .modifier(FooterShape())
    }
}

private struct FooterShape: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .frame(height: 60)
    }
}

private struct QuietNote: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
    }
}

private struct UninstallLock: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private struct UninstallAppRow: View {
    let uninstall: AppUninstall

    var body: some View {
        UninstallRow(
            path: uninstall.app.path,
            title: uninstall.name,
            detail: uninstall.appNeedsAdministrator
                ? String(localized: "Needs an administrator password. Drag it to the Trash in Finder.")
                : RelatedFiles.location(of: uninstall.app.path),
            size: uninstall.app.size,
            detailLines: uninstall.appNeedsAdministrator ? 3 : 1
        ) {
            if uninstall.appNeedsAdministrator {
                UninstallLock()
            } else {
                Toggle(isOn: .constant(true)) { Text(uninstall.name) }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(true)
            }
        }
    }
}

private struct UninstallFileRow: View {
    let uninstall: AppUninstall
    let file: CollectedFile

    var body: some View {
        UninstallRow(
            path: file.path,
            title: file.relatedKind?.label ?? file.name,
            detail: RelatedFiles.location(of: file.path),
            size: file.size,
            onTap: { uninstall.setTicked(file, !uninstall.ticked.contains(file.path)) }
        ) {
            Toggle(isOn: Binding(
                get: { uninstall.ticked.contains(file.path) },
                set: { uninstall.setTicked(file, $0) }
            )) {
                Text(verbatim: "\(file.relatedKind?.label ?? file.name), \(RelatedFiles.location(of: file.path))")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(uninstall.step != .choosing)
        }
    }
}

/// Every row has the same columns, whether it can be checked or not.
private struct UninstallRow<Mark: View>: View {
    let path: String
    let title: String
    let detail: String
    let size: Int64?
    var detailLines = 1
    var onTap: (() -> Void)?
    @ViewBuilder let mark: Mark

    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            mark.frame(width: 16)
            HStack(spacing: 10) {
                Image(nsImage: icon ?? FileIcon.cached(for: path) ?? FileIcon.folder)
                    .resizable()
                    .frame(width: FileColumns.icon, height: FileColumns.icon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(detailLines)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(path)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap?() }
            if let size {
                Text(ByteFormatter.formatFileSize(size))
                    .font(.system(.callout, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            .accessibilityLabel("Show \(title) in Finder")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .frame(minHeight: 42)
        .accessibilityElement(children: .contain)
        .task(id: path) {
            await FileIcon.warm(path)
            icon = FileIcon.cached(for: path)
        }
    }
}

private struct UninstallResult: View {
    let uninstall: AppUninstall
    let outcome: AppUninstall.Outcome

    private var nothingMoved: Bool { outcome.appStayed || (outcome.movedPaths.isEmpty && !outcome.failures.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: nothingMoved ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(nothingMoved ? .orange : .green)
                    .accessibilityHidden(true)
                Group {
                    if outcome.appStayed {
                        Text("“\(uninstall.name)” couldn’t be moved, so nothing else was touched.")
                    } else {
                        Text("Moved \(ByteFormatter.formatFileSize(outcome.movedBytes)) to the Trash")
                    }
                }
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                if outcome.removedHelper {
                    Text("Its background helper may keep running until you log out.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 56)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                if uninstall.appNeedsAdministrator {
                    UninstallAppRow(uninstall: uninstall)
                }
                if !outcome.failures.isEmpty {
                    if !outcome.appStayed {
                        Text("\(outcome.failures.count) couldn't be removed")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 6)
                    }
                    ForEach(outcome.failures) { failure in
                        UninstallRow(path: failure.path, title: failure.name, detail: failure.reason, size: nil, detailLines: 4) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            A11y.announce(outcome.appStayed
                ? String(localized: "“\(uninstall.name)” couldn’t be moved, so nothing else was touched.")
                : String(localized: "Moved \(ByteFormatter.formatFileSize(outcome.movedBytes)) to the Trash"))
        }
    }
}
