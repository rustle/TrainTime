import SwiftUI

/// The station's calls as a list, a day per section.
struct TrainListView: View {
    let timeline: TrainTimeline
    let freshness: StationFreshness
    @Environment(\.calendar) private var calendar
    var body: some View {
        List {
            ForEach(timeline.days) { day in
                Section(header: Text(day.title(calendar: calendar))) {
                    ForEach(day.rows) { row in
                        NavigationLink(value: TrainDestination(row: row)) {
                            StationTrainRow(row: row,
                                            isStale: freshness.isStale(row.id),
                                            age: freshness.rowAges[row.id])
                        }
                    }
                }
            }
        }
#if os(tvOS)
            .listStyle(.grouped)
#else
            .listStyle(.insetGrouped)
#endif
    }
}

#if DEBUG
#Preview {
    let rows = TrainRow.previewRows(calendar: PreviewAppComponent.calendar)
    NavigationStack {
        TrainListView(timeline: TrainTimeline(rows: rows,
                                              calendar: PreviewAppComponent.calendar),
                      freshness: StationFreshness(rows: rows,
                                                  policy: PreviewAppComponent.staleness))
            .navigationTitle("Utica")
    }
        .environment(\.calendar, PreviewAppComponent.calendar)
}
#endif // DEBUG
