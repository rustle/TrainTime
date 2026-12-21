import AsyncAlgorithms
import Foundation
import GRDB
import os
import SwiftConcurrencySerialQueue

protocol WriteUserDataForStationProvider: Sendable {
    /// Writes every change in one step, so a reorder that touches several
    /// stations lands whole.
    func writeUserData(_ changes: [StationUserDataChange]) async throws
}

extension WriteUserDataForStationProvider {
    func writeUserDataForStation(code: String,
                                 isFavorite: Bool?) async throws {
        try await writeUserData([StationUserDataChange(code: code,
                                                       isFavorite: isFavorite,
                                                       sortOrder: nil)])
    }
}

extension DatabasePool: WriteUserDataForStationProvider {
    func writeUserData(_ changes: [StationUserDataChange]) async throws {
        try await write { db in
            for change in changes {
                var userData = try StationUserData
                    .filter(StationUserData.Columns.code == change.code)
                    .fetchOne(db) ?? StationUserData(code: change.code,
                                                     isFavorite: nil)
                userData.isFavorite = change.isFavorite
                userData.sortOrder = change.isFavorite == true ? change.sortOrder : nil
                try userData.upsert(db)
            }
        }
    }
}

enum StationsLoadError: Error, Equatable {
    /// The fetch worked but listed no stations.
    case emptyResponse
}

struct StationsService: Sendable {
    private let fetchAllStationsProvider: FetchAllStationsProvider
    private let writeStationsProvider: WriteStationsProvider
    private let stationsStreamProvider: StationsStreamProvider
    private let writeUserDataForStationProvider: WriteUserDataForStationProvider
    init(fetchAllStationsProvider: FetchAllStationsProvider,
         writeStationsProvider: WriteStationsProvider,
         stationsStreamProvider: StationsStreamProvider,
         writeUserDataForStationProvider: WriteUserDataForStationProvider) {
        self.fetchAllStationsProvider = fetchAllStationsProvider
        self.writeStationsProvider = writeStationsProvider
        self.stationsStreamProvider = stationsStreamProvider
        self.writeUserDataForStationProvider = writeUserDataForStationProvider
    }
    private let loadQueue = SerialQueueThrowing()
    func load() async throws {
        Logger.service.debug("Fetching stations")
        let stations = try await loadQueue
            .enqueue { _ in
                try await fetchStationsWithRetry()
            }
        Logger.service.debug("Saving stations")
        try await writeStationsProvider.writeStations(stations)
    }
    private func fetchStationsWithRetry() async throws -> [Station] {
        try await withRetry(attempts: 3,
                            initialBackoff: .milliseconds(500),
                            isRetryable: { APIService.isTransient($0) }) { _ in
            let stations = try await fetchAllStationsProvider.fetchStations()
            // Writing replaces the stored list, so an empty answer would
            // delete every station. There is never really no station: the
            // API answers this way while it is starting up. Throwing here
            // gets it another attempt and leaves what is stored alone.
            guard !stations.isEmpty else {
                throw StationsLoadError.emptyResponse
            }
            return stations
        }
    }
    func writeUserData(_ changes: [StationUserDataChange]) async throws {
        try await writeUserDataForStationProvider
            .writeUserData(changes)
    }
    func stations() async throws -> any AsyncThrowingSendableSequence<[Station]> {
        try await stationsStreamProvider.stations()
    }
}
