import Foundation

/// Decides when fetched data is old enough to say so.
struct StalenessPolicy: Sendable {
    static let standardInterval: TimeInterval = 5 * 60
    /// Data older than this is stale.
    let staleAfter: TimeInterval
    let now: @Sendable () -> Date
    /// The age of data fetched at `fetchedAt`, or nil while it's still fresh.
    /// Data with no recorded fetch counts as stale.
    func staleAge(of fetchedAt: Date?) -> DataAge? {
        let now = now()
        if let fetchedAt, now.timeIntervalSince(fetchedAt) <= staleAfter {
            return nil
        }
        return DataAge(fetchedAt: fetchedAt,
                       now: now)
    }
}

/// How long ago data was fetched, as of `now`.
struct DataAge: Equatable, Sendable {
    let fetchedAt: Date?
    let now: Date
    /// "Updated 12 minutes ago".
    var description: LocalizedStringResource {
        guard let fetchedAt else {
            return "Update time unknown"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        let age = formatter.localizedString(for: fetchedAt,
                                            relativeTo: now)
        return "Updated \(age)"
    }
}

/// Which of a station's rows are stale, and whether one notice can cover them.
struct StationFreshness: Equatable, Sendable {
    /// The age of the newest row, when every row is stale.
    let stationAge: DataAge?
    /// The ages of the stale rows, when only some of them are.
    let rowAges: [TrainRow.ID: DataAge]
    /// True for every stale row, including those the station's notice covers.
    func isStale(_ id: TrainRow.ID) -> Bool {
        stationAge != nil || rowAges[id] != nil
    }
    init(rows: [TrainRow],
         policy: StalenessPolicy) {
        var ages: [TrainRow.ID: DataAge] = [:]
        for row in rows {
            ages[row.id] = policy.staleAge(of: row.fetchedAt)
        }
        if !rows.isEmpty, ages.count == rows.count {
            stationAge = policy.staleAge(of: rows.compactMap(\.fetchedAt).max())
            rowAges = [:]
        } else {
            stationAge = nil
            rowAges = ages
        }
    }
}
