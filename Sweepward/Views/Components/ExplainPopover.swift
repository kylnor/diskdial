import SwiftUI

struct ExplainPopover: View {
    let item: ExplainedItem
    let source: ExplanationSource
    @Environment(ItemExplainer.self) private var explainer
    @Environment(\.dismiss) private var dismiss
    @State private var explanation: ItemExplanation?
    @State private var facts: ItemFacts?

    private var requestID: String { "\(source.revision)|\(item.path)|\(source.isPartial)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("What is this?", systemImage: "questionmark.circle")
                    .font(.headline)
                Spacer()
                Button("Close explanation", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    itemHeader
                    if let explanation {
                        purposeSection(explanation)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Looking up an explanation…")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    factsSection
                    Text("This explanation stays on your Mac. File contents are never read.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
        .frame(width: 420, height: 620)
        .accessibilityIdentifier("whatIsThisPopover")
        .task(id: requestID) {
            let metadata = await ItemFactsProvider.metadata(item: item, source: source)
            guard !Task.isCancelled else { return }
            let answer = await explainer.explain(metadata)
            guard !Task.isCancelled else { return }
            explanation = answer
        }
        .task(id: requestID) {
            let measured = await ItemFactsProvider.facts(item: item, source: source)
            guard !Task.isCancelled else { return }
            facts = measured
        }
    }

    private var itemHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.name)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Text(ByteFormatter.formatFileSize(item.allocatedSize))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let host = source.host {
                Label("on \(host)", systemImage: "server.rack")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(item.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func purposeSection(_ answer: ItemExplanation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(confidenceLabel(answer.confidence))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(confidenceTint(answer.confidence))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(confidenceTint(answer.confidence).opacity(0.14), in: Capsule())
                Text(answer.impact.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(impactTint(answer.impact))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(impactTint(answer.impact).opacity(0.14), in: Capsule())
                if answer.matchedByName {
                    Text("By folder name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(answer.whatItIs)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Probably created by")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(answer.creator)
                        .font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("If you delete it")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(answer.deletionNote)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(sourceFooter(answer))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var factsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Measured facts")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            if let facts {
                if item.kind == "directory" {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(facts.regularFiles.formatted()) observed files; \(facts.folders.formatted()) subfolders")
                            .font(.callout)
                            .monospacedDigit()
                        let formats = facts.formats.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                        if !formats.isEmpty {
                            Text(formats.prefix(3).map { "\($0.value.formatted()) \($0.key)" }.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let stem = facts.filenameStem {
                            Text("\(facts.matchingNames.formatted()) filenames share “\(stem)”")
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    if item.kind == "directory" {
                        dateRow("Newest file change", date: facts.newestFileChange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        dateRow("Last modified", date: facts.itemModificationDate)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    dateRow("Latest recorded open", date: facts.lastRecordedOpen)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if item.kind == "directory", let folderDate = facts.itemModificationDate {
                    LabeledContent("Folder entry modified", value: folderDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    if item.kind == "directory", facts.datedFiles < facts.regularFiles {
                        Text("Modification dates available for \(facts.datedFiles) of \(facts.regularFiles) observed files.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if facts.isRemote {
                        Text("Opening history is not available from this SSH scan.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Opening records available for \(facts.availableOpeningRecords) of \(facts.regularFiles) observed files (\(facts.checkedOpeningRecords) checked). Recorded openings do not cover every way a file can be used.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if facts.openingQueryIncomplete {
                            Text("Opening lookup was limited; these records do not cover the whole selection.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if facts.isPartial {
                        Text("Inventory coverage is incomplete. Counts and newest dates describe observed files only.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if facts.excluded > 0 {
                        Text("\(facts.excluded) unreadable entries, links, mount points or special entries excluded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("As of this scan: \(facts.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading available metadata…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func dateRow(_ title: LocalizedStringKey, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let date {
                Text(date.formatted(.relative(presentation: .named)))
                    .font(.callout.weight(.medium))
                    .help(date.formatted(date: .complete, time: .shortened))
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Not available")
                    .font(.callout)
            }
        }
    }

    private func confidenceLabel(_ confidence: ExplanationConfidence) -> LocalizedStringKey {
        switch confidence {
        case .known: "Known"
        case .guess: "On-device AI guess"
        case .unknown: "Unknown"
        }
    }

    private func confidenceTint(_ confidence: ExplanationConfidence) -> Color {
        switch confidence {
        case .known: .teal
        case .guess: .indigo
        case .unknown: .secondary
        }
    }

    private func impactTint(_ impact: DeletionImpact) -> Color {
        switch impact {
        case .usuallyRecreated: .green
        case .mayContainUserData: .orange
        case .systemManaged: .blue
        case .unknown: .secondary
        }
    }

    private func sourceFooter(_ answer: ItemExplanation) -> LocalizedStringKey {
        switch answer.confidence {
        case .guess: "Guess by on-device AI. Check before relying on it."
        case .known: answer.matchedByName ? "Recognized name; purpose may vary." : "Known location"
        case .unknown: "Not recognized."
        }
    }
}
