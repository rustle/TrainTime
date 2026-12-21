import Amtrak
import Foundation
import os
import Observation
import SwiftConcurrencySerialQueue

@MainActor
@Observable
final class StationViewState {
    private(set) var station: Station
    var title: String {
        station.displayName
    }
    private(set) var trains: [TrainRow] = [] {
        didSet {
            timeline = TrainTimeline(rows: trains,
                                     calendar: component.calendar)
            // A listed train is followed by the observation again.
            for row in trains where unlistedRows[row.id] != nil {
                unlistedRows[row.id] = nil
            }
        }
    }
    /// `trains` grouped by day, which is what both view modes scan.
    private(set) var timeline: TrainTimeline
    /// The current row for a call, or nil once the station stops listing it.
    func row(id: TrainRow.ID) -> TrainRow? {
        trains.first { $0.id == id }
    }
    /// The last refresh of each train the station doesn't list. The trains
    /// observation only follows listed trains, so this is the one place a
    /// refresh of any other train can be seen.
    private var unlistedRows: [TrainRow.ID: TrainRow] = [:]
    /// The newest row for a call the station doesn't list, or nil when it
    /// hasn't been refreshed since it was dropped.
    func unlistedRow(id: TrainRow.ID) -> TrainRow? {
        unlistedRows[id]
    }
    /// True when the last attempt to refresh the station failed: the station
    /// request did, or every train fetch did. After a failed station request
    /// the trains already known are still refreshed.
    /// Trains that fail on their own only age, see `StationFreshness`.
    private(set) var stationRefreshFailed = false
    /// Trains whose own refresh last failed, by `Train.trainID`.
    private(set) var failedTrainIDs: Set<String> = []
    /// Trains the last station load couldn't fetch, by `Train.trainID`.
    private var unfetchedTrainIDs: Set<String> = []
    /// How many of those trains have no row at all. A train with a stored
    /// row only ages. One that was never fetched would otherwise be missing
    /// with nothing to say so.
    var missingTrainCount: Int {
        unfetchedTrainIDs
            .subtracting(trains.map(\.train.trainID))
            .count
    }
    private var loadsInFlight = 0
    /// True while a load or a station refresh is running.
    var isLoading: Bool {
        loadsInFlight > 0
    }
    /// True once a load has finished, whether or not it worked. Until then
    /// an empty list means nothing has been heard yet, not that there are
    /// no trains.
    private(set) var hasLoaded = false
    let component: StationComponent
    init(station: Station,
         component: StationComponent) {
        self.station = station
        self.component = component
        self.timeline = TrainTimeline(rows: [],
                                      calendar: component.calendar)
        loadDebounce = Debounce(duration: .milliseconds(150),
                                tolerance: .milliseconds(100)) { [weak self] refreshStation, _ in
            await self?._load(refreshStation: refreshStation)
        }
    }
    // It's weird for this too stay here and not move to a service
    // but it's coordinating two services right now.
    // Might make one service that packs up the two to clean this up.
    private let loadQueue = SerialQueueThrowing()
    private var loadDebounce: Debounce<Bool>?
    /// The one way in for user intent. Returns when the effect finishes.
    func dispatch(_ action: StationAction) async {
        switch action {
        case .load:
            await load(refreshStation: false)
        case .refreshStation:
            await load(refreshStation: true)
        case .refreshTrain(let trainID):
            await refresh(trainID: trainID)
        }
    }
    private func load(refreshStation: Bool) async {
        Logger.viewState.debug("StationViewState: load(refreshStation: \(refreshStation))")
        // Might be nice to have refreshStation latch during debounce
        await loadDebounce?.emit(value: refreshStation).value
    }
    private func _load(refreshStation: Bool) async {
        let stationCode = station.code
        loadsInFlight += 1
        defer {
            loadsInFlight -= 1
        }
        do {
            try await observeDatabaseIfNeeded()
            // `observedTrainIdentifiers` is the observation's dedup key, not a
            // record of the newest list: its two writers (the refresh below and
            // the station observation) have no ordering between them, so it can
            // hold an older list than this call already knows about. Reading it
            // here would hand a stale list to `keeping:` and delete the stops of
            // every train the refresh had just added.
            let trainIdentifiers: [String]
            var stationFetchFailed = false
            if (refreshStation) {
                Logger.viewState.debug("StationViewState: Refresh station")
                // Use the station the refresh returned: `self.station` is only
                // updated later, by the database observation.
                let refreshed: Station?
                do {
                    refreshed = try await loadQueue
                        .enqueue { [stationService=self.component.stationService] _ in
                            try await stationService.load(stationCode: stationCode)
                        }
                } catch where !Self.isCancellation(error) {
                    // The list of trains couldn't be refreshed, but the trains
                    // already known still can be.
                    Logger.viewState.error("StationViewState: station refresh error \(error)")
                    refreshed = nil
                    stationFetchFailed = true
                }
                if let refreshed {
                    trainIdentifiers = refreshed.trainIdentifiers
                    try await observeTrains(identifiers: trainIdentifiers,
                                            at: stationCode)
                } else {
                    trainIdentifiers = station.trainIdentifiers
                }
            } else {
                trainIdentifiers = station.trainIdentifiers
            }
            Logger.viewState.debug("StationViewState: Refresh trains")
            let result = try await loadQueue
                .enqueue { [trainService=self.component.trainService] _ in
                    try await trainService
                        .load(batchSize: 3,
                              identifiers: trainIdentifiers,
                              at: stationCode)
                }
            failedTrainIDs.subtract(result.updated.union(result.departed))
            unfetchedTrainIDs = result.failed
            if refreshStation || !trainIdentifiers.isEmpty {
                stationRefreshFailed = stationFetchFailed || result.isTotalFailure
            }
            hasLoaded = true
        } catch {
            Logger.viewState.error("StationViewState: load() error \(error)")
            if !Self.isCancellation(error) {
                stationRefreshFailed = true
                hasLoaded = true
            }
        }
    }
    /// Leaving a screen mid refresh is not a failure worth showing.
    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
    /// Refetches one call only, for a pull to refresh on that train's detail.
    /// The database observation publishes the result for a listed train. A
    /// train the station doesn't list is kept in `unlistedRows`.
    private func refresh(trainID: String) async {
        Logger.viewState.debug("StationViewState: refresh(trainID: \(trainID))")
        let stationCode = station.code
        do {
            let result = try await loadQueue
                .enqueue { [trainService=self.component.trainService] _ in
                    try await trainService.load(identifier: trainID,
                                                at: stationCode)
                }
            switch result {
            case .updated(let train):
                failedTrainIDs.remove(trainID)
                unfetchedTrainIDs.remove(trainID)
                if !station.trainIdentifiers.contains(trainID) {
                    let row = TrainRow(trainAtStop: train)
                    unlistedRows[row.id] = row
                }
            case .departed:
                failedTrainIDs.remove(trainID)
                unfetchedTrainIDs.remove(trainID)
            case .failed:
                failedTrainIDs.insert(trainID)
            }
        } catch {
            Logger.viewState.error("StationViewState: refresh(trainID:) error \(error)")
            if !Self.isCancellation(error) {
                failedTrainIDs.insert(trainID)
            }
        }
    }
    private var stationTask: Task<Void, any Error>?
    private var trainsTask: Task<Void, any Error>?
    private var observedTrainIdentifiers: [String]?
    private func observeDatabaseIfNeeded() async throws {
        if stationTask == nil {
            let stationStream = try await self.component.stationService.station(code: station.code)
            stationTask = Task { @MainActor [weak self] in
                do {
                    for try await station in stationStream {
                        guard let self else {
                            break
                        }
                        guard let station else {
                            // A concurrent stations refresh can briefly delete this
                            // row; wait for it to come back rather than ending the
                            // observation for the view's lifetime.
                            continue
                        }
                        self.station = station
                        do {
                            // The station's train list changes over time; the trains
                            // observation has to be rebuilt to follow it.
                            try await self.observeTrains(identifiers: station.trainIdentifiers,
                                                         at: station.code)
                        } catch {
                            Logger.viewState.error("StationViewState: observeTrains() error \(error)")
                        }
                    }
                } catch {
                    Logger.viewState.error("StationViewState: station observation error \(error)")
                }
                // The observation is over, whether it failed or finished. Drop
                // it so the next load builds a new one instead of leaving the
                // view following a dead stream for the rest of its lifetime.
                self?.stationTask = nil
            }
        }
        try await observeTrains(identifiers: station.trainIdentifiers,
                                at: station.code)
    }
    private var trainsObservationGeneration = 0
    private func observeTrains(identifiers: [String],
                               at stationCode: String) async throws {
        guard observedTrainIdentifiers != identifiers else {
            return
        }
        // Claim these identifiers before suspending, so a concurrent call for
        // the same list is a no-op and a call for a *newer* list supersedes
        // this one rather than racing it.
        observedTrainIdentifiers = identifiers
        trainsObservationGeneration += 1
        let generation = trainsObservationGeneration
        let trainsStream: any AsyncThrowingSendableSequence<[TrainAtStop]>
        do {
            trainsStream = try await self.component.trainService
                .trains(identifiers: identifiers,
                        at: stationCode)
        } catch {
            // Release the claim, or the guard above would block every retry
            // and leave the view with no train observation at all.
            if generation == trainsObservationGeneration {
                observedTrainIdentifiers = nil
            }
            throw error
        }
        guard generation == trainsObservationGeneration else {
            // A newer list won while we were suspended; leave its task alone.
            return
        }
        trainsTask?.cancel()
        trainsTask = Task { @MainActor [weak self] in
            for try await trains in trainsStream {
                guard let self else {
                    break
                }
                guard generation == self.trainsObservationGeneration else {
                    // Cancellation is cooperative, so a value this task had
                    // already resumed with can land after a newer observation
                    // replaced it. Publishing it would leave the view showing
                    // the old list until the *new* observation happens to emit.
                    break
                }
                // Sorted here so views can count on chronological order.
                self.trains = trains
                    .map(TrainRow.init(trainAtStop:))
                    .sorted()
            }
        }
    }
}
