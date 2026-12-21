import Amtrak
import SwiftUI

/// Navigates to one train's call. Identity is the call alone, so the value
/// still matches after a refresh changes the row's times.
struct TrainDestination: Hashable {
    static func == (lhs: TrainDestination,
                    rhs: TrainDestination) -> Bool {
        lhs.row.id == rhs.row.id
    }
    /// The row as it was when the link was followed.
    let row: TrainRow
    func hash(into hasher: inout Hasher) {
        hasher.combine(row.id)
    }
}

/// Keeps a train's detail current with the station. When the station stops
/// listing the train, the last known row stays on screen.
struct TrainDetailScreen: View {
    /// The station's row for this train, or nil when it lists none.
    let currentRow: TrainRow?
    /// The last refresh of this train since the station stopped listing it.
    let refreshedRow: TrainRow?
    let stationName: String
    /// The current row's age, once it's stale.
    let age: DataAge?
    let refreshFailed: Bool
    @State private var lastKnownRow: TrainRow
    init(destination: TrainDestination,
         currentRow: TrainRow?,
         refreshedRow: TrainRow?,
         stationName: String,
         age: DataAge?,
         refreshFailed: Bool) {
        self.currentRow = currentRow
        self.refreshedRow = refreshedRow
        self.stationName = stationName
        self.age = age
        self.refreshFailed = refreshFailed
        _lastKnownRow = State(initialValue: destination.row)
    }
    var body: some View {
        TrainDetailView(row: currentRow ?? refreshedRow ?? lastKnownRow,
                        stationName: stationName,
                        isListed: currentRow != nil,
                        age: age,
                        refreshFailed: refreshFailed)
            .onChange(of: currentRow,
                      initial: true) { _, newRow in
                if let newRow {
                    lastKnownRow = newRow
                }
            }
    }
}

/// Everything the feed says about one train's call at one station.
struct TrainDetailView: View {
    let row: TrainRow
    let stationName: String
    /// False once the station no longer lists this train. The row is then the
    /// last one known.
    var isListed: Bool = true
    /// Set once the row is stale.
    var age: DataAge?
    /// True when the last refresh of this train failed.
    var refreshFailed: Bool = false
    /// The refreshed values arrive as a new `row`, from the station's store.
    @Environment(\.dispatchStationAction) private var dispatch
    private var train: Train {
        row.train
    }
    private var stop: Stop {
        row.stop
    }
    var body: some View {
        List {
            if !isListed {
                Section {
                    Label("This train is no longer listed at \(stationName). These are the last known details.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            if refreshFailed || age != nil {
                Section {
                    FreshnessNotice(age: age,
                                    refreshFailed: refreshFailed)
                }
            }
            Section {
                VStack(alignment: .leading,
                       spacing: 6) {
                    Text(row.title)
                        .font(.title2.bold())
                    if let route = row.route {
                        Text(route)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        TrainStatusBadge(row: row,
                                         isStale: age != nil)
                        TrainPlatformLabel(row: row)
                    }
                        .padding(.top, 2)
                }
                    .padding(.vertical, 4)
            }
            Section("At \(stationName)") {
                LabeledContent("Scheduled Arrival") {
                    TrainTimeText(date: stop.schArr)
                }
                LabeledContent("Scheduled Departure") {
                    TrainTimeText(date: stop.schDep)
                }
                if let arr = stop.arr {
                    LabeledContent("Arrival") {
                        TrainTimeText(date: arr)
                    }
                }
                if let dep = stop.dep {
                    LabeledContent("Departure") {
                        TrainTimeText(date: dep)
                    }
                }
                if let platform = stop.platform, !platform.isEmpty {
                    LabeledContent("Track",
                                   value: platform)
                }
            }
            Section("Train") {
                LabeledContent("Number",
                               value: train.trainNum)
                if let provider = train.provider, !provider.isEmpty {
                    LabeledContent("Operator",
                                   value: provider)
                }
                if let eventName = train.eventName, !eventName.isEmpty {
                    LabeledContent("Next Station",
                                   value: eventName)
                }
                if let velocity = train.velocity, velocity > 0 {
                    LabeledContent("Speed",
                                   value: "\(Int(velocity.rounded())) mph")
                }
                LabeledContent("Last Updated") {
                    TrainTimeText(date: train.lastValTS)
                }
            }
            if let statusMsg = train.statusMsg, !statusMsg.isEmpty {
                Section("Status") {
                    Text(statusMsg)
                }
            }
            if !train.alerts.isEmpty {
                Section("Alerts") {
                    ForEach(Array(train.alerts.enumerated()),
                            id: \.offset) { _, alert in
                        Text(alert.message)
                    }
                }
            }
        }
            .navigationTitle("Train \(train.trainNum)")
#if os(tvOS)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await dispatch(.refreshTrain(trainID: train.trainID))
                        }
                    } label: {
                        Label("Refresh",
                              systemImage: "arrow.clockwise")
                    }
                }
            }
#else
            .navigationBarTitleDisplayMode(.inline)
#endif
            .refreshable {
                await dispatch(.refreshTrain(trainID: train.trainID))
            }
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        TrainDetailView(row: TrainRow.previewRows(calendar: PreviewAppComponent.calendar)[1],
                        stationName: "Utica")
    }
        .environment(\.calendar, PreviewAppComponent.calendar)
}

#Preview("No Longer Listed") {
    NavigationStack {
        TrainDetailView(row: TrainRow.previewRows(calendar: PreviewAppComponent.calendar)[1],
                        stationName: "Utica",
                        isListed: false)
    }
        .environment(\.calendar, PreviewAppComponent.calendar)
}
#endif // DEBUG
