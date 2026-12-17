import SwiftUI

struct ScanStatusBar<Leading: View>: View {
    let isScanning: Bool
    var phase: ScanPhase = .scanning
    var stepsCompleted = 0
    var stepsTotal = 0
    let progressFraction: Double?
    let scannedBytes: Int64
    let itemsScanned: Int
    let scanStartDate: Date?
    let scanDuration: TimeInterval
    @ViewBuilder let leading: Leading

    private var scanStatus: String {
        let items = String(localized: "\(itemsScanned) items")
        return String(localized: "Scanning: \(ByteFormatter.formatFileSize(scannedBytes)) (\(items))")
    }

    private var filesPerSecond: String {
        guard let scanStartDate, itemsScanned > 0 else { return "" }
        let elapsed = Date().timeIntervalSince(scanStartDate)
        guard elapsed > 0 else { return "" }
        return String(localized: "\(Int(Double(itemsScanned) / elapsed)) files/sec")
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                leading
                    .padding(.leading, 14)
                Spacer(minLength: 0)
                status
                    .accessibilityElement(children: .combine)
                    .font(.footnote)
                    .lineLimit(1)
                    .frame(minWidth: isScanning ? 190 : nil, alignment: .trailing)
                    .padding(.trailing, 14)
                    .layoutPriority(isScanning ? 0 : 1)
            }
            .frame(height: ItemExplanationStrip.height + 6)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var status: some View {
        if isScanning && phase == .checkingChanges {
            HStack(spacing: 6) {
                IndeterminateSpinner(diameter: 11, lineWidth: 1.5)
                Text("Checking what changed since the last scan…")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if isScanning && phase == .applyingChanges {
            HStack(spacing: 6) {
                LinearCapacityBar(
                    fraction: Double(stepsCompleted) / Double(max(stepsTotal, 1)),
                    tint: .accentColor,
                    height: 4
                )
                .frame(width: 80)
                ViewThatFits(in: .horizontal) {
                    Text("Updating changed folders (\(stepsCompleted) of \(stepsTotal))")
                    Text("\(stepsCompleted) of \(stepsTotal)")
                }
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        } else if isScanning {
            HStack(spacing: 6) {
                if let progressFraction {
                    LinearCapacityBar(
                        fraction: progressFraction,
                        tint: .accentColor,
                        height: 4
                    )
                    .frame(width: 80)
                } else {
                    IndeterminateSpinner(diameter: 11, lineWidth: 1.5)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text(itemsScanned > 0 ? scanStatus : String(localized: "Scanning…"))
                            .foregroundStyle(.secondary)
                        if !filesPerSecond.isEmpty {
                            Text(verbatim: "· \(filesPerSecond)")
                                .informativeTertiary()
                        }
                    }
                    Text(itemsScanned > 0 ? scanStatus : String(localized: "Scanning…"))
                        .foregroundStyle(.secondary)
                    Text(itemsScanned > 0 ? ByteFormatter.formatFileSize(scannedBytes) : String(localized: "Scanning…"))
                        .foregroundStyle(.secondary)
                }
            }
        } else if scanDuration > 0 {
            Text(DurationFormatter.scanDuration(scanDuration))
                .informativeTertiary()
        }
    }
}
