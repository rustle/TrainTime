import Amtrak
import Foundation
import Testing
@testable import TrainTime

private let now = iso8601("2026-12-17T12:00:00Z")
private let policy = StalenessPolicy(staleAfter: 5 * 60,
                                     now: { now })

private func makeRow(trainNum: String,
                     minutesSinceFetch: Double?) -> TrainRow {
    TrainRow(
        trainAtStop: TrainAtStop(
            train: Train(trainNum: trainNum,
                         trainNumRaw: trainNum,
                         trainID: "\(trainNum)-1",
                         createdAt: now,
                         updatedAt: now,
                         lastValTS: now),
            stop: Stop(code: "UCA",
                       schArr: now,
                       schDep: now),
            fetchedAt: minutesSinceFetch.map { now.addingTimeInterval(-$0 * 60) }
        )
    )
}

struct StalenessTests {
    @Test func dataIsFreshUpToTheThreshold() {
        #expect(policy.staleAge(of: now) == nil)
        #expect(policy.staleAge(of: now.addingTimeInterval(-5 * 60)) == nil)
        #expect(policy.staleAge(of: now.addingTimeInterval(-5 * 60 - 1)) != nil)
    }
    @Test func unrecordedFetchTimeIsStale() throws {
        let age = try #require(policy.staleAge(of: nil))
        #expect(String(localized: age.description) == "Update time unknown")
    }
    @Test func ageIsMeasuredAgainstTheInjectedClock() throws {
        let age = try #require(policy.staleAge(of: now.addingTimeInterval(-12 * 60)))
        #expect(String(localized: age.description) == "Updated 12 minutes ago")
    }
    @Test func onlyStaleRowsAreMarkedWhenSomeAreFresh() {
        let fresh = makeRow(trainNum: "48", minutesSinceFetch: 1)
        let stale = makeRow(trainNum: "63", minutesSinceFetch: 12)
        let freshness = StationFreshness(rows: [fresh, stale],
                                         policy: policy)
        #expect(freshness.stationAge == nil)
        #expect(Set(freshness.rowAges.keys) == [stale.id])
        #expect(!freshness.isStale(fresh.id))
        #expect(freshness.isStale(stale.id))
    }
    @Test func oneNoticeCoversStationWhenEveryRowIsStale() {
        let newer = makeRow(trainNum: "48", minutesSinceFetch: 12)
        let older = makeRow(trainNum: "63", minutesSinceFetch: 40)
        let unknown = makeRow(trainNum: "64", minutesSinceFetch: nil)
        let freshness = StationFreshness(rows: [older, newer, unknown],
                                         policy: policy)
        #expect(freshness.stationAge == DataAge(fetchedAt: newer.fetchedAt,
                                                now: now))
        #expect(freshness.rowAges.isEmpty)
        #expect(freshness.isStale(newer.id))
    }
    @Test func stationWithoutRowsIsNotStale() {
        let freshness = StationFreshness(rows: [],
                                         policy: policy)
        #expect(freshness.stationAge == nil)
        #expect(freshness.rowAges.isEmpty)
    }
}
