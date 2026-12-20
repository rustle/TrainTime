import SwiftUI

/// One call at a station, sized for scanning a list.
struct StationTrainRow: View {
    let row: TrainRow
    var isStale: Bool = false
    /// Set when the row has to show its own age, because its neighbors are
    /// fresh and no station notice covers it.
    var age: DataAge?
    var body: some View {
        HStack(alignment: .top,
               spacing: 12) {
            TrainDepartureTime(row: row)
            VStack(alignment: .leading,
                   spacing: 3) {
                Text(row.title)
                    .font(.headline)
                Text(row.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TrainStatusBadge(row: row,
                                     isStale: isStale)
                    TrainPlatformLabel(row: row)
                }
                TrainAgeLabel(age: age)
            }
            Spacer(minLength: 0)
        }
            .padding(.vertical, 4)
            .opacity(row.progress == .departed ? 0.55 : 1)
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        List {
            ForEach(TrainRow.previewRows(calendar: PreviewAppComponent.calendar)) { row in
                let age = PreviewAppComponent.staleness.staleAge(of: row.fetchedAt)
                StationTrainRow(row: row,
                                isStale: age != nil,
                                age: age)
            }
        }
    }
        .environment(\.calendar, PreviewAppComponent.calendar)
}
#endif // DEBUG
