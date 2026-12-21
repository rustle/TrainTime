import Amtrak
import Foundation
import GRDB
import os

protocol FetchTrainProvider: Sendable {
    func fetchTrain(identifier: String,
                    at stop: String) async throws -> TrainAtStop
}

extension APIService: FetchTrainProvider {}

/// The result of fetching a batch of trains for one station.
struct FetchedTrainsAtStop: Sendable {
    /// Trains that were fetched successfully.
    var trains: [TrainAtStop] = []
    /// Identifiers the API definitively reports as no longer stopping at the
    /// station. Transient failures are *not* listed here, so their persisted
    /// stops survive until the API says otherwise.
    var departedIdentifiers: Set<String> = []
    /// Identifiers that could not be fetched, after retries.
    var failedIdentifiers: Set<String> = []
}

/// What a station's batch load did for each train it asked about.
struct TrainsLoadResult: Sendable, Equatable {
    var updated: Set<String> = []
    var departed: Set<String> = []
    var failed: Set<String> = []
    /// True when there were trains to fetch and the API answered for none.
    var isTotalFailure: Bool {
        !failed.isEmpty && updated.isEmpty && departed.isEmpty
    }
}

/// What a single train's load did.
enum TrainLoadResult: Sendable, Equatable {
    /// The call as fetched. A caller that isn't observing this train has no
    /// other way to see it.
    case updated(TrainAtStop)
    /// The train no longer calls at the station, so its stop was dropped.
    case departed
    /// The fetch failed after retries. What was stored is unchanged.
    case failed
}

struct FetchTrainsProvider: Sendable {
    let fetchTrainProvider: FetchTrainProvider
    /// Stamps each fetched train, so its age can be shown later.
    let now: @Sendable () -> Date
    init(fetchTrainProvider: FetchTrainProvider,
         now: @escaping @Sendable () -> Date) {
        self.fetchTrainProvider = fetchTrainProvider
        self.now = now
    }
    enum FetchOutcome: Sendable {
        case fetched(TrainAtStop)
        /// The train exists but no longer calls at the requested station.
        case departed(String)
        case failed(String)
    }
    func fetchTrain(identifier: String,
                    at stop: String) async throws -> FetchOutcome {
        do {
            return try await withRetry(attempts: 3,
                                       initialBackoff: .milliseconds(500),
                                       isRetryable: { APIService.isTransient($0) }) { _ in
                do {
                    var train = try await fetchTrainProvider.fetchTrain(identifier: identifier,
                                                                        at: stop)
                    train.fetchedAt = now()
                    return .fetched(train)
                } catch AmtrakClientError.noStationFound {
                    // Deterministic, not transient: returning short-circuits the retry.
                    return .departed(identifier)
                } catch AmtrakClientError.noTrainFound {
                    // The run itself is gone (finished, or the ID was recycled),
                    // so its stop here is stale too. Also deterministic.
                    return .departed(identifier)
                } catch let error as URLError where error.code == .cancelled {
                    // URLSession reports a cancelled task its own way. Not a
                    // failure, and not worth another attempt.
                    throw CancellationError()
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Whatever the last attempt threw, a cancelled fetch didn't fail.
            try Task.checkCancellation()
            Logger.service.error("Failed to fetch train \(identifier) after retries: \(error)")
            return .failed(identifier)
        }
    }
    func fetchTrains(batchSize: Int,
                     identifiers: [String],
                     at stop: String) async throws -> FetchedTrainsAtStop {
        var result = FetchedTrainsAtStop()
        result.trains.reserveCapacity(identifiers.count)
        try await withThrowingTaskGroup(of: FetchOutcome.self) { group in
            var index = 0
            func addNextTask() {
                guard index < identifiers.count else { return }
                let id = identifiers[index]
                index += 1
                group.addTask {
                    try await fetchTrain(identifier: id,
                                         at: stop)
                }
            }
            while index < min(batchSize, identifiers.count) {
                addNextTask()
            }
            while let outcome = try await group.next() {
                switch outcome {
                case .fetched(let train):
                    result.trains.append(train)
                case .departed(let id):
                    result.departedIdentifiers.insert(id)
                case .failed(let id):
                    result.failedIdentifiers.insert(id)
                }
                addNextTask()
            }
        }
        return result
    }
}

protocol WriteTrainsProvider: Sendable {
    func writeTrainAtStop(_: [TrainAtStop],
                          at stop: String,
                          keeping identifiers: Set<String>) async throws -> Void
    /// Writes one train's call at `stop`, leaving every other train's stop
    /// there alone. A nil `train` means the API says the call is gone, so the
    /// persisted stop for `identifier` is dropped.
    func writeTrainAtStop(_ train: TrainAtStop?,
                          identifier: String,
                          at stop: String) async throws -> Void
}

extension DatabasePool: WriteTrainsProvider {
    func writeTrainAtStop(_ train: TrainAtStop?,
                          identifier: String,
                          at stop: String) async throws {
        try await write { db in
            guard let train else {
                try StopRecord
                    .filter(StopRecord.Columns.stationCode == stop)
                    .filter(StopRecord.Columns.trainID == identifier)
                    .deleteAll(db)
                return
            }
            try train.train.upsert(db)
            try StopRecord(trainID: train.train.trainID,
                           stationCode: train.stop.code,
                           stop: train.stop,
                           fetchedAt: train.fetchedAt)
                .upsert(db)
        }
    }
    func writeTrainAtStop(_ trains: [TrainAtStop],
                          at stop: String,
                          keeping identifiers: Set<String>) async throws {
        try await write { db in
            // Drop stops this station no longer serves, so a train that stops
            // being listed here can't linger in the joined observation.
            try StopRecord
                .filter(StopRecord.Columns.stationCode == stop)
                .filter(!identifiers.contains(StopRecord.Columns.trainID))
                .deleteAll(db)
            try trains.forEach { train in
                try train.train.upsert(db)
                try StopRecord(trainID: train.train.trainID,
                               stationCode: train.stop.code,
                               stop: train.stop,
                               fetchedAt: train.fetchedAt)
                    .upsert(db)
            }
        }
    }
}

protocol TrainsStreamProvider: Sendable {
    func trains(identifiers: [String],
                at stop: String) async throws -> any AsyncThrowingSendableSequence<[TrainAtStop]>
}

extension DatabasePool: TrainsStreamProvider {
    func trains(identifiers: [String],
                at stop: String) async throws -> any AsyncThrowingSendableSequence<[TrainAtStop]> {
        ValueObservation
            .tracking { db in
                let stopAlias = TableAlias()
                let request = Train
                    .filter(ids: identifiers)
                    .including(required: Train.stopRecords
                        .aliased(stopAlias)
                        .filter(StopRecord.Columns.stationCode == stop)
                        .order(stopAlias[StopRecord.Columns.schArr])
                        .forKey(TrainAtStop.stopKey)
                    )
                return try TrainAtStop
                    .fetchAll(db,
                              request)
            }
            .values(in: self)
    }
}

struct TrainService: Sendable {
    let fetchTrainsProvider: FetchTrainsProvider
    let writeTrainsProvider: WriteTrainsProvider
    let trainsStreamProvider: TrainsStreamProvider
    init(fetchTrainProvider: FetchTrainProvider,
         writeTrainsProvider: WriteTrainsProvider,
         trainsStreamProvider: TrainsStreamProvider,
         now: @escaping @Sendable () -> Date) {
        self.fetchTrainsProvider = .init(fetchTrainProvider: fetchTrainProvider,
                                         now: now)
        self.writeTrainsProvider = writeTrainsProvider
        self.trainsStreamProvider = trainsStreamProvider
    }
    init(fetchTrainsProvider: FetchTrainsProvider,
         writeTrainsProvider: WriteTrainsProvider,
         trainsStreamProvider: TrainsStreamProvider) {
        self.fetchTrainsProvider = fetchTrainsProvider
        self.writeTrainsProvider = writeTrainsProvider
        self.trainsStreamProvider = trainsStreamProvider
    }
    @discardableResult
    func load(batchSize: Int = 3,
              identifiers: [String],
              at stop: String) async throws -> TrainsLoadResult {
        guard !identifiers.isEmpty else {
            // Nothing to fetch, and nothing to keep either: writing an empty
            // `keeping` set would delete every stop cached for this station.
            // An empty list mostly means the station's detail hasn't been
            // fetched yet, not that it serves no trains.
            return TrainsLoadResult()
        }
        let result = try await fetchTrainsProvider
            .fetchTrains(batchSize: batchSize,
                         identifiers: identifiers,
                         at: stop)
        let liveIdentifiers = Set(identifiers)
            .subtracting(result.departedIdentifiers)
        try await writeTrainsProvider.writeTrainAtStop(result.trains,
                                                       at: stop,
                                                       keeping: liveIdentifiers)
        return TrainsLoadResult(updated: Set(result.trains.map(\.train.trainID)),
                                departed: result.departedIdentifiers,
                                failed: result.failedIdentifiers)
    }
    /// Refreshes a single train's call at `stop`, for a pull to refresh on
    /// that train alone. Unlike `load`, other trains' stops are never touched:
    /// this isn't a statement about the station's whole list.
    @discardableResult
    func load(identifier: String,
              at stop: String) async throws -> TrainLoadResult {
        switch try await fetchTrainsProvider.fetchTrain(identifier: identifier,
                                                        at: stop) {
        case .fetched(let train):
            try await writeTrainsProvider.writeTrainAtStop(train,
                                                           identifier: identifier,
                                                           at: stop)
            return .updated(train)
        case .departed:
            try await writeTrainsProvider.writeTrainAtStop(nil,
                                                           identifier: identifier,
                                                           at: stop)
            return .departed
        case .failed:
            // Transient. Keep what's persisted, as the batch load does.
            return .failed
        }
    }
    func trains(identifiers: [String],
                at stop: String) async throws -> any AsyncThrowingSendableSequence<[TrainAtStop]> {
        try await trainsStreamProvider.trains(identifiers: identifiers,
                                              at: stop)
    }
}
