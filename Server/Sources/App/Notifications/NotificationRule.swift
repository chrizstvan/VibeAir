import Foundation
import AirCore

enum NotificationDecision: Equatable {
    case none
    case worsening(AirCategory)
    case possibleWorsening(AirCategory)
}

struct LastNotification {
    let category: AirCategory
    let sentAt: Date
}

enum NotificationRule {
    static let cooldown: TimeInterval = 6 * 3600
    static let memory: TimeInterval = 24 * 3600
    static let alertFrom: AirCategory = .sensitive

    static func decide(
        estimates: [CellEstimate],
        last: LastNotification?,
        sensitive: Bool,
        now: Date
    ) -> NotificationDecision {
        guard estimates.count >= 2 else { return .none }

        if let last, now.timeIntervalSince(last.sentAt) < cooldown {
            return .none
        }

        let count = Double(estimates.count)
        let mid = estimates.map(\.pm25).reduce(0, +) / count
        let low = estimates.map(\.low).reduce(0, +) / count
        let confident = PM25.category(forConcentration: low)
        let likely = PM25.category(forConcentration: mid)

        let baseline: AirCategory
        if let last, now.timeIntervalSince(last.sentAt) < memory {
            baseline = last.category
        } else {
            baseline = .moderate
        }

        if confident >= alertFrom, confident > baseline {
            return .worsening(confident)
        }
        if sensitive, likely >= alertFrom, likely > baseline {
            return .possibleWorsening(likely)
        }
        return .none
    }
}
