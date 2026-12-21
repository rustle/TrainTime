import Amtrak
import os
import SwiftUI

struct StationList: View {
    struct Row: View {
        let row: StationRow
        /// Every favorite's code in the order shown, when this row is a
        /// favorite that can be moved.
        var favoriteCodes: [String]?
        @Environment(\.dispatchStationListAction) private var dispatch
        private var code: String {
            row.station.code
        }
        private func toggleFavorite() {
            dispatch.send(.setFavorite(code: code,
                                       isFavorite: row.station.isFavorite != true))
        }
        private func move(_ order: [String]) {
            dispatch.send(.setFavoriteOrder(order))
        }
        var body: some View {
            VStack(alignment: .center) {
                HStack(alignment: .center) {
                    Text(row.title)
                        .font(.largeTitle)
                        .bold()
                    Spacer()
                    if row.station.isFavorite == true {
                        Image(systemName: "star.circle.fill")
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .foregroundStyle(.amtrakTravelBlue)
                            .frame(width: 20)
                            .accessibilityLabel("Favorite")
                    }
                    Text(row.station.code)
                        .font(.title2.monospaced())
                }
                .padding(.vertical)
            }
                // One element per row so the move actions below attach to
                // the station rather than to a piece of it.
                .accessibilityElement(children: .combine)
                .accessibilityActions {
                    if let favoriteCodes {
                        if favoriteCodes.first != code {
                            Button("Move Up") {
                                move(favoriteCodes.moving(code, by: -1))
                            }
                            Button("Move to Top") {
                                move(favoriteCodes.moving(code, toIndex: 0))
                            }
                        }
                        if favoriteCodes.last != code {
                            Button("Move Down") {
                                move(favoriteCodes.moving(code, by: 1))
                            }
                            Button("Move to Bottom") {
                                move(favoriteCodes.moving(code, toIndex: favoriteCodes.count))
                            }
                        }
                    }
                }
#if os(tvOS)
                .contextMenu {
                    Button {
                        toggleFavorite()
                    } label: {
                        if row.station.isFavorite == true {
                            Label("Unfavorite", systemImage: "star.fill")
                        } else {
                            Label("Favorite", systemImage: "star")
                        }
                    }
                    if let favoriteCodes {
                        Divider()
                        Button("Move Up", systemImage: "arrow.up") {
                            move(favoriteCodes.moving(code, by: -1))
                        }
                            .disabled(favoriteCodes.first == code)
                        Button("Move Down", systemImage: "arrow.down") {
                            move(favoriteCodes.moving(code, by: 1))
                        }
                            .disabled(favoriteCodes.last == code)
                        Button("Move to Top", systemImage: "arrow.up.to.line") {
                            move(favoriteCodes.moving(code, toIndex: 0))
                        }
                            .disabled(favoriteCodes.first == code)
                        Button("Move to Bottom", systemImage: "arrow.down.to.line") {
                            move(favoriteCodes.moving(code, toIndex: favoriteCodes.count))
                        }
                            .disabled(favoriteCodes.last == code)
                    }
                }
#else
                .swipeActions(edge: .leading,
                              allowsFullSwipe: true) {
                    Button {
                        toggleFavorite()
                    } label: {
                        if row.station.isFavorite == true {
                            Image(systemName: "star.fill")
                                .tint(.amtrakTravelBlue)
                        } else {
                            Image(systemName: "star")
                        }
                    }
                }
#endif
        }
    }
    @State var state: StationListState
    init(component: StationListDependency) {
        state = .init(component: component)
    }
    var body: some View {
//        let _ = Self._printChanges()
        let favoriteCodes = state.favoriteRows.map(\.station.code)
        NavigationStack {
            List {
                // With no stations to show, the overlay below says so instead.
                let showsLoadFailure = state.loadFailed && !state.allRows.isEmpty
                if showsLoadFailure || state.favoritesWriteFailed {
                    Section {
                        if showsLoadFailure {
                            FailureNotice(text: "Couldn\u{2019}t refresh stations")
                        }
                        if state.favoritesWriteFailed {
                            FailureNotice(text: "Couldn\u{2019}t save favorites")
                        }
                    }
                }
                if let filteredRows = state.filteredRows {
                    ForEach(filteredRows) { row in
                        stationRow(row)
                    }
                } else if state.favoriteRows.isEmpty {
                    ForEach(state.allRows) { row in
                        stationRow(row)
                    }
                } else {
                    // Favorites get their own section so the drop targets
                    // are unambiguous and a drag can't leave the favorites.
                    Section("Favorites") {
                        ForEach(state.favoriteRows) { row in
                            stationRow(row,
                                       favoriteCodes: favoriteCodes)
                        }
                            .onMove { source, destination in
                                // The order as shown, with the move applied.
                                state.send(.setFavoriteOrder(favoriteCodes.moving(fromOffsets: source,
                                                                                  toOffset: destination)))
                            }
                    }
                    Section("Stations") {
                        ForEach(state.otherRows) { row in
                            stationRow(row)
                        }
                    }
                }
            }
                .overlay {
                    if state.allRows.isEmpty {
                        if state.isLoading || !state.hasLoaded {
                            ProgressView("Loading Stations")
                        } else if state.loadFailed {
                            ContentUnavailableView {
                                Label("Couldn\u{2019}t Load Stations",
                                      systemImage: "exclamationmark.arrow.circlepath")
                            } description: {
                                Text("The station list isn\u{2019}t available right now.")
                            } actions: {
                                Button("Try Again") {
                                    state.send(.load)
                                }
                            }
                        }
                    }
                }
                .navigationDestination(for: Station.self) { station in
                    StationView(state: .init(station: station,
                                             component: state.component.makeStationComponent()))
                }
                .navigationTitle("Stations")
                .searchable(text: Binding(get: { state.query },
                                          set: { state.send(.setQuery($0)) }),
                            prompt: "Search Stations")
                .onSubmit(of: .search) {
                    state.send(.submitQuery)
                }
                .refreshable {
                    await state.dispatch(.load)
                }
                .task {
                    await state.dispatch(.load)
                }
#if !os(tvOS)
                .toolbar {
                    if !state.favoriteRows.isEmpty {
                        EditButton()
                    }
                }
#endif
                .environment(\.dispatchStationListAction, StationListDispatch(state))
        }
    }
    private func stationRow(_ row: StationRow,
                            favoriteCodes: [String]? = nil) -> some View {
        Row(row: row,
            favoriteCodes: favoriteCodes)
            .background {
                if !row.station.trainIdentifiers.isEmpty {
                    NavigationLink(value: row.station) {
                        EmptyView()
                    }
                        .opacity(0)
                }
            }
    }
}

#if DEBUG
#Preview {
    StationList(component: PreviewAppComponent().makeStationListComponent())
}
#endif // DEBUG
