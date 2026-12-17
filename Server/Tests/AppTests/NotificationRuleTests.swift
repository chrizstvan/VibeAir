import Testing
import Foundation
import AirCore
@testable import App

private let now = Date(timeIntervalSince1970: 1_795_000_000)

private func estimates(_ pm25: Double, halfWidth: Double, hours: Int = 3) -> [CellEstimate] {
    Array(repeating: CellEstimate(pm25: pm25, low: pm25 - halfWidth,
                                  high: pm25 + halfWidth, sensorCount: 1), count: hours)
}

private func last(_ category: AirCategory, hoursAgo: Double) -> LastNotification {
    LastNotification(category: category, sentAt: now.addingTimeInterval(-hoursAgo * 3600))
}

@Test func needsAtLeastTwoHours() {
    #expect(NotificationRule.decide(estimates: estimates(80, halfWidth: 10, hours: 1),
                                    last: nil, sensitive: false, now: now) == .none)
}

@Test func confidentWorseningIsSent() {
    #expect(NotificationRule.decide(estimates: estimates(48, halfWidth: 10),
                                    last: nil, sensitive: false, now: now) == .worsening(.sensitive))
}

@Test func uncertainWorseningOnlyForSensitiveProfile() {
    let data = estimates(40, halfWidth: 10)   // tengah 40 (sensitif), bawah 30 (sedang)
    #expect(NotificationRule.decide(estimates: data, last: nil, sensitive: false, now: now) == .none)
    #expect(NotificationRule.decide(estimates: data, last: nil, sensitive: true, now: now)
            == .possibleWorsening(.sensitive))
}

@Test func cooldownBlocksEverything() {
    #expect(NotificationRule.decide(estimates: estimates(80, halfWidth: 10),
                                    last: last(.sensitive, hoursAgo: 2),
                                    sensitive: false, now: now) == .none)
}

@Test func afterCooldownOnlyWorseCategoryIsSent() {
    let previous = last(.sensitive, hoursAgo: 7)
    #expect(NotificationRule.decide(estimates: estimates(48, halfWidth: 10),
                                    last: previous, sensitive: false, now: now) == .none)
    #expect(NotificationRule.decide(estimates: estimates(80, halfWidth: 10),
                                    last: previous, sensitive: false, now: now) == .worsening(.unhealthy))
}

@Test func memoryResetsAfterADay() {
    #expect(NotificationRule.decide(estimates: estimates(48, halfWidth: 10),
                                    last: last(.sensitive, hoursAgo: 25),
                                    sensitive: false, now: now) == .worsening(.sensitive))
}
