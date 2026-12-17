import SwiftUI

extension DeletionImpact {
    var tint: Color {
        switch self {
        case .usuallyRecreated: .green
        case .mayContainUserData: .orange
        case .installedSoftware: .purple
        case .systemManaged: .blue
        case .unknown: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .usuallyRecreated: "arrow.triangle.2.circlepath"
        case .mayContainUserData: "person.fill"
        case .installedSoftware: "shippingbox.fill"
        case .systemManaged: "gearshape.fill"
        case .unknown: "questionmark"
        }
    }
}

extension DeletionVerdict {
    var tint: Color {
        switch self {
        case .protected: .secondary
        case .impact(let impact): impact.tint
        }
    }

    var symbol: String {
        switch self {
        case .protected: "lock.fill"
        case .impact(let impact): impact.symbol
        }
    }
}
