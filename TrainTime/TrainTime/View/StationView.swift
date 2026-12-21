import Amtrak
import SwiftUI

/// How the station's calls are presented.
enum StationViewMode: String, CaseIterable, Identifiable, Sendable {
    /// A day per section, one row per call.
    case list
    /// A time rail with a now marker.
    case timeline
    var id: String {
        rawValue
    }
    var title: LocalizedStringResource {
        switch self {
        case .list:
            return "List"
        case .timeline:
            return "Timeline"
        }
    }
}

struct StationView: View {
    @AppStorage("StationViewMode") private var mode: StationViewMode = .list
    @State var state: StationViewState
    /// What stands in for the list while there are no rows. An empty list
    /// only means no trains once a load has finished and nothing failed.
    @ViewBuilder
    private func emptyState(refreshFailed: Bool) -> some View {
        if state.isLoading || !state.hasLoaded {
            ProgressView("Loading Trains")
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
        } else if refreshFailed || state.missingTrainCount > 0 {
            ContentUnavailableView {
                Label("Couldn\u{2019}t Load Trains",
                      systemImage: "exclamationmark.arrow.circlepath")
            } description: {
                Text("Train times for \(state.title) aren\u{2019}t available right now.")
            } actions: {
                Button("Try Again") {
                    Task {
                        await state.dispatch(.refreshStation)
                    }
                }
            }
        } else {
#if os(tvOS)
            ContentUnavailableView("No Trains Scheduled",
                                   systemImage: "train.side.front.car",
                                   description: Text("Select Refresh to reload \(state.title)."))
#else
            ContentUnavailableView("No Trains Scheduled",
                                   systemImage: "train.side.front.car",
                                   description: Text("Pull to refresh \(state.title)."))
#endif
        }
    }
    private func content(freshness: StationFreshness,
                         refreshFailed: Bool) -> some View {
        // With no rows, the empty state says what went wrong instead.
        let hasRows = !state.timeline.isEmpty
        return Group {
            if !hasRows {
                emptyState(refreshFailed: refreshFailed)
            } else {
                switch mode {
                case .list:
                    TrainListView(timeline: state.timeline,
                                  freshness: freshness)
                case .timeline:
                    TrainTimelineView(timeline: state.timeline,
                                      freshness: freshness)
                }
            }
        }
            .safeAreaInset(edge: .top) {
                VStack(alignment: .leading,
                       spacing: 0) {
                    Picker("View", selection: $mode) {
                        ForEach(StationViewMode.allCases) { mode in
                            Text(mode.title)
                                .tag(mode)
                        }
                    }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    FreshnessNotice(age: freshness.stationAge,
                                    refreshFailed: hasRows && refreshFailed,
                                    missingTrainCount: hasRows ? state.missingTrainCount : 0)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                }
#if os(tvOS)
                    .background(.regularMaterial)
#else
                    .background(.bar)
#endif
            }
    }
    var body: some View {
        let rows = state.trains
        let refreshFailed = state.stationRefreshFailed
        let failedTrainIDs = state.failedTrainIDs
        FreshnessTicker {
            content(freshness: StationFreshness(rows: rows,
                                                policy: state.component.staleness),
                    refreshFailed: refreshFailed)
        }
            // Declared here and not on the rows. A refresh can move a row to
            // another day or remove it, and the open detail has to survive that.
            .navigationDestination(for: TrainDestination.self) { destination in
                // A pushed screen doesn't inherit this view's environment.
                FreshnessTicker {
                    let row = state.row(id: destination.row.id)
                    TrainDetailScreen(destination: destination,
                                      currentRow: row,
                                      refreshedRow: state.unlistedRow(id: destination.row.id),
                                      stationName: state.title,
                                      age: row.flatMap { state.component.staleness.staleAge(of: $0.fetchedAt) },
                                      refreshFailed: failedTrainIDs.contains(destination.row.train.trainID))
                }
                    .environment(\.calendar, state.component.calendar)
                    .environment(\.dispatchStationAction, StationDispatch(state))
            }
            .navigationTitle(state.title)
#if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
#if os(tvOS)
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await state.dispatch(.refreshStation)
                        }
                    } label: {
                        Label("Refresh",
                              systemImage: "arrow.clockwise")
                    }
                }
#endif
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(destination: {
                        StationLocationView(station: state.station)
                    }, label: {
                        Label("Station Location",
                              systemImage: "map")
                    })
                }
            }
            .refreshable {
                await state.dispatch(.refreshStation)
            }
            .task {
                await state.dispatch(.load)
            }
            // The calendar every date in this screen is grouped and labelled
            // with, so the views agree with the timeline's day boundaries.
            .environment(\.calendar, state.component.calendar)
            .environment(\.dispatchStationAction, StationDispatch(state))
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        StationView(
            state: .init(
                station: .init(
                    name: "Utica",
                    code: "UCA",
                    trainIdentifiers: ["48-1"]
                ),
                component: PreviewAppComponent().makeStationListComponent().makeStationComponent()
            )
        )
    }
}
#endif // DEBUG
