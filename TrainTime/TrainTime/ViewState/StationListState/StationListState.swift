import Amtrak
import Observation
import os
import Foundation
import SwiftConcurrencySerialQueue

@MainActor
@Observable
final class StationListState {
    var selectedStation: StationRow?
    private(set) var allRows: [StationRow] = []
    /// Favorites in the user's order; the rows a person can move.
    private(set) var favoriteRows: [StationRow] = []
    /// Everything that isn't a favorite, by name.
    private(set) var otherRows: [StationRow] = []
    private(set) var filteredRows: [StationRow]?
    private(set) var query: String = ""
    /// True when the last attempt to refresh the stations failed.
    private(set) var loadFailed = false
    private var loadsInFlight = 0
    /// True while a load is running.
    var isLoading: Bool {
        loadsInFlight > 0
    }
    /// True once a load has finished, whether or not it worked. Until then
    /// an empty list means nothing has been heard yet.
    private(set) var hasLoaded = false
    /// True when the last write of favorites failed and nothing is left to
    /// try again. The rows have gone back to what is stored.
    private(set) var favoritesWriteFailed = false
    let component: StationListDependency
    init(component: StationListDependency) {
        self.component = component
        loadDebounce = Debounce(duration: .milliseconds(150),
                                tolerance: .milliseconds(100)) { [weak self] _, _ in
            await self?._load()
        }
        writeDebounce = Debounce(duration: .milliseconds(150),
                                 tolerance: .milliseconds(100)) { [weak self] _, _ in
            await self?.writePendingChanges()
        }
        observe()
    }
    func update(filteredRows: [StationRow]?) {
        if self.filteredRows != filteredRows {
            self.filteredRows = filteredRows
        }
    }
    /// What the database last reported. A failed write goes back to this.
    @ObservationIgnored private var observedRows: [StationRow] = []
    /// The one path for state the store doesn't decide: the database
    /// observation, a sync from another device, and a revert.
    private func update(allRows: [StationRow]) {
        observedRows = allRows
        if self.allRows != allRows {
            Logger.viewState.debug("Update allRows")
            self.allRows = allRows
            favoriteRows = allRows.filter { $0.station.isFavorite == true }
            otherRows = allRows.filter { $0.station.isFavorite != true }
        }
    }
    private let search = Search<[StationRow]>(initialValue: []) { query, rows in
        rows.search(query: query)
    }
    @ObservationIgnored private var loadDebounce: Debounce<Void>?
    // MARK: - Actions
    /// The one way in for user intent. The action's state change is applied
    /// before this returns, so the next render and its accessibility state
    /// are already right. The task finishes when the effect does. A write
    /// that a later action supersedes finishes early, and the later action's
    /// task covers it.
    @discardableResult
    func send(_ action: StationListAction) -> Task<Void, Never> {
        switch action {
        case .load:
            Logger.viewState.debug("StationListState: load")
            return loadDebounce?.emit() ?? Task {}
        case .setFavorite(let code, let isFavorite):
            return setFavorite(code: code,
                               isFavorite: isFavorite)
        case .setFavoriteOrder(let codes):
            return setFavoriteOrder(codes)
        case .setQuery(let query):
            if self.query != query {
                self.query = query
            }
            return Task {}
        case .submitQuery:
            search.flush()
            return Task {}
        }
    }
    /// Sends `action` and returns when its effect finishes.
    func dispatch(_ action: StationListAction) async {
        await send(action).value
    }
    private func _load() async {
        loadsInFlight += 1
        defer {
            loadsInFlight -= 1
        }
        do {
            try await observeDatabaseIfNeeded()
            try await component.stationsService.load()
            loadFailed = false
            hasLoaded = true
        } catch {
            Logger.viewState.error("StationListState: load() error \(error)")
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                loadFailed = true
                hasLoaded = true
            }
        }
    }
    // MARK: - Favorites
    private var favoritePositions: [FavoritePosition] {
        favoriteRows.map {
            FavoritePosition(code: $0.station.code,
                             sortOrder: $0.station.favoriteSortOrder)
        }
    }
    /// Favorites or unfavorites a station. Does nothing when the station is
    /// already as asked. A new favorite goes to the end of the favorites, the
    /// way Weather, Stocks and Clock add to their lists.
    private func setFavorite(code: String,
                             isFavorite: Bool) -> Task<Void, Never> {
        if !isFavorite, let index = favoriteRows.firstIndex(where: { $0.station.code == code }) {
            var favorites = favoriteRows
            let row = favorites.remove(at: index)
            var others = otherRows
            others.sortedInsert(row.updating(isFavorite: nil,
                                             sortOrder: nil))
            return apply(favorites: favorites,
                         others: others,
                         changes: [FavoritesOrdering.changeRemoving(code)])
        } else if isFavorite, let index = otherRows.firstIndex(where: { $0.station.code == code }) {
            var others = otherRows
            let row = others.remove(at: index)
            let changes = FavoritesOrdering.changes(adding: code,
                                                    to: favoritePositions)
            return apply(favorites: favoriteRows + [row.updating(isFavorite: true,
                                                                 sortOrder: nil)],
                         others: others,
                         changes: changes)
        }
        return Task {}
    }
    /// Puts the favorites in `codes` order. Codes that aren't favorites are
    /// ignored, and favorites the order leaves out keep their place after
    /// the ones it names.
    private func setFavoriteOrder(_ codes: [String]) -> Task<Void, Never> {
        let current = favoriteRows.map(\.station.code)
        let rowsByCode = Dictionary(favoriteRows.map { ($0.station.code, $0) },
                                    uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        let named = codes.filter { rowsByCode[$0] != nil && seen.insert($0).inserted }
        let order = named + current.filter { !seen.contains($0) }
        guard order != current else {
            return Task {}
        }
        let favorites = order.compactMap { rowsByCode[$0] }
        let changes = FavoritesOrdering.changes(
            for: favorites.map {
                FavoritePosition(code: $0.station.code,
                                 sortOrder: $0.station.favoriteSortOrder)
            },
            moved: order.elementsMoved(from: current)
        )
        return apply(favorites: favorites,
                     others: otherRows,
                     changes: changes)
    }
    /// Shows the change right away and persists it shortly after. Rows carry
    /// the positions being written so the database's echo compares equal and
    /// a second move before the write lands still sees current positions.
    private func apply(favorites: [StationRow],
                       others: [StationRow],
                       changes: [StationUserDataChange]) -> Task<Void, Never> {
        let sortOrders = Dictionary(changes.map { ($0.code, $0.sortOrder) },
                                    uniquingKeysWith: { first, _ in first })
        favoriteRows = favorites.map { row in
            guard let sortOrder = sortOrders[row.station.code] else {
                return row
            }
            return row.updating(isFavorite: true,
                                sortOrder: sortOrder)
        }
        otherRows = others
        allRows = favoriteRows + otherRows
        return enqueue(changes)
    }
    // MARK: - Writing
    /// Changes waiting for the debounce, latest per station, in the order
    /// they were made.
    @ObservationIgnored private var pendingChanges: [StationUserDataChange] = []
    @ObservationIgnored private var writeDebounce: Debounce<Void>?
    private func enqueue(_ changes: [StationUserDataChange]) -> Task<Void, Never> {
        for change in changes {
            pendingChanges.removeAll { $0.code == change.code }
            pendingChanges.append(change)
        }
        return writeDebounce?.emit() ?? Task {}
    }
    /// The newest write. Each write waits for the one before it.
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    /// Writes what is pending, after any write already running. The write
    /// runs in its own task because the debounce cancels its handler when a
    /// later action arrives, and a write stopped halfway would lose changes
    /// the user still sees.
    private func writePendingChanges() async {
        let previous = writeTask
        let task = Task {
            await previous?.value
            await self.writePendingChangesNow()
        }
        writeTask = task
        await task.value
    }
    private func writePendingChangesNow() async {
        let changes = pendingChanges
        pendingChanges.removeAll()
        guard !changes.isEmpty else {
            return
        }
        do {
            try await component.stationsService
                .writeUserData(changes)
            favoritesWriteFailed = false
        } catch {
            Logger.viewState.error("Failed to write user data for \(changes.map(\.code)) - \(error.localizedDescription)")
            favoritesWriteFailed = true
            if pendingChanges.isEmpty {
                update(allRows: observedRows)
            } else {
                // Changes made since this write started have a write on its
                // way. That write takes these along, so they are saved with
                // it or reverted with it. A newer change to a station wins.
                let newer = Set(pendingChanges.map(\.code))
                pendingChanges.insert(contentsOf: changes.filter { !newer.contains($0.code) },
                                      at: 0)
            }
        }
    }
    // MARK: - Observation
    @ObservationIgnored private var rowsTask: Task<Void, any Error>?
    private func observeDatabaseIfNeeded() async throws {
        guard rowsTask == nil else {
            return
        }
        let stationsStream = try await self.component.stationsService.stations()
        rowsTask = Task { @MainActor in
            for try await stations in stationsStream {
                update(allRows: stations.map(StationRow.init(station:)))
            }
        }
    }
    private func observe() {
        withObservationTracking {
            search.update(value: allRows)
            search.update(query: query)
            filteredRows = search.filteredValue
        } onChange: {
            Task { @MainActor in
                self.observe()
            }
        }
    }
}

private extension StationRow {
    func updating(isFavorite: Bool?,
                  sortOrder: Double?) -> StationRow {
        var station = self.station
        station.isFavorite = isFavorite
        station.favoriteSortOrder = sortOrder
        return StationRow(station: station)
    }
}
