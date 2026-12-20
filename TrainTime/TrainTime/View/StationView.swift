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
    var body: some View {
        Group {
            if state.timeline.isEmpty {
#if os(tvOS)
                ContentUnavailableView("No Trains Scheduled",
                                       systemImage: "train.side.front.car",
                                       description: Text("Select Refresh to reload \(state.title)."))
#else
                ContentUnavailableView("No Trains Scheduled",
                                       systemImage: "train.side.front.car",
                                       description: Text("Pull to refresh \(state.title)."))
#endif
            } else {
                switch mode {
                case .list:
                    TrainListView(timeline: state.timeline)
                case .timeline:
                    TrainTimelineView(timeline: state.timeline)
                }
            }
        }
            // Declared here and not on the rows. A refresh can move a row to
            // another day or remove it, and the open detail has to survive that.
            .navigationDestination(for: TrainDestination.self) { destination in
                // A pushed screen doesn't inherit this view's environment.
                TrainDetailScreen(destination: destination,
                                  currentRow: state.row(id: destination.row.id),
                                  stationName: state.title)
                    .environment(\.calendar, state.component.calendar)
                    .environment(\.dispatchStationAction, StationDispatch(state))
            }
            .navigationTitle(state.title)
#if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .safeAreaInset(edge: .top) {
                Picker("View", selection: $mode) {
                    ForEach(StationViewMode.allCases) { mode in
                        Text(mode.title)
                            .tag(mode)
                    }
                }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
#if os(tvOS)
                    .background(.regularMaterial)
#else
                    .background(.bar)
#endif
            }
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
