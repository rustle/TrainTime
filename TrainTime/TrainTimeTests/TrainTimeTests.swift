import enum Amtrak.TrainState
import AsyncAlgorithms
import Testing
@testable import TrainTime

extension AsyncSequence {
    func firstArrayFromStream<T>() async throws -> [T]? where Self.Element == [T], Self: Sendable {
        try await first { _ in
            true
        }
    }
    func firstElementFromStream<T>() async throws -> T? where Self.Element == T?, Self: Sendable {
        try await compactMap {
            $0
        }
            .first { _ in
                true
            }
    }
    func firstElementFromFirstArrayFromStream<T>() async throws -> T? where Self.Element == [T], Self: Sendable {
        try await compactMap(\.first)
            .first { _ in
                true
            }
    }
}

struct TrainTimeTests {
    @Test func fetchAllStationsContainsUCA() async throws {
        let apiService = TestAPIService()
        let stations = try await apiService.fetchStations()
        #expect(stations.contains(.ucaFixture))
    }
    @Test func fetchStationUCA() async throws {
        let apiService = TestAPIService()
        let station = try await apiService.fetchStation(code: "UCA")
        #expect(station == .ucaFixture)
    }
    @Test func stationsServiceLoadsAllStations() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let service = StationsService(
            fetchAllStationsProvider: TestAPIService(),
            writeStationsProvider: testDB.cacheConnection,
            stationsStreamProvider: StationsStreamDatabaseProvider(cacheConnection: testDB.cacheConnection,
                                                                   userDataConnection: testDB.userDataConnection),
            writeUserDataForStationProvider: TestUserDataProvider()
        )

        try await service.load()

        let stations = try #require(
            try await service.stations().firstArrayFromStream()
        )

        let fixtures: Set<Station> = [.ucaFixture, .rocFixture, .syrFixture, .nypFixture]
        #expect(Set(stations) == fixtures)
    }
    @Test func stationServiceLoadsUCAAndTrain48() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let apiService = TestAPIService()
        let stationService = StationService(
            fetchStationProvider: apiService,
            writeStationProvider: testDB.cacheConnection,
            stationStreamProvider: testDB.cacheConnection
        )
        let trainService = TrainService(
            fetchTrainProvider: apiService,
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )

        let ucaTrainIdentifiers = Station.ucaFixture.trainIdentifiers
        try await stationService.load(stationCode: "UCA")
        try await trainService.load(identifiers: ucaTrainIdentifiers,
                                    at: "UCA")

        let station = try #require(
            try await stationService.station(code: "UCA")
                .firstElementFromStream()
        )

        let trains = try #require(
            try await trainService.trains(identifiers: ucaTrainIdentifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(station == .ucaFixture)
        #expect(trains.map(\.train.trainID) == ["280-2", "284-2", "63-2", "48-1", "281-2", "64-2"])
    }
    @Test func trainsStreamWithStationCodeLoadsStopForThatStation() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let trainService = TrainService(
            fetchTrainProvider: TestAPIService(),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        for train in trains {
            #expect(train.stop.code == "UCA")
        }
    }
    @Test func trainThatNoLongerStopsAtStationIsRemoved() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        // 48-1 stops calling at UCA.
        let trainService = TrainService(
            fetchTrainProvider: TestFailingAPIService(failing: ["48-1"],
                                                      error: TestFailingAPIService.noStationFound(id: "UCA")),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        let identifiersAtStop: [String] = trains.map(\.train.trainID)
        #expect(!identifiersAtStop.contains("48-1"))
    }
    @Test func trainRunThatNoLongerExistsIsRemoved() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        // 48-1 finished its run, so the API no longer knows the ID at all.
        let trainService = TrainService(
            fetchTrainProvider: TestFailingAPIService(failing: ["48-1"],
                                                      error: TestFailingAPIService.noTrainFound(id: "48-1")),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        let identifiersAtStop: [String] = trains.map(\.train.trainID)
        #expect(!identifiersAtStop.contains("48-1"))
    }
    @Test func emptyIdentifierListKeepsPersistedStops() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        let trainService = TrainService(fetchTrainProvider: TestAPIService(),
                                        writeTrainsProvider: testDB.cacheConnection,
                                        trainsStreamProvider: testDB.cacheConnection)
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        // A station whose detail hasn't been fetched yet has no identifiers.
        // That says nothing about which trains stop there, so it mustn't be
        // read as "keep none of them".
        try await trainService.load(identifiers: [],
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(trains.map(\.train.trainID).contains("48-1"))
    }
    @Test func cancelledLoadWritesNothing() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        let trainService = TrainService(
            fetchTrainProvider: TestErrorsAPIService(errors: [
                "63-2": TestFailingAPIService.noStationFound(id: "UCA"),
                "48-1": CancellationError(),
            ]),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        await #expect(throws: CancellationError.self) {
            try await trainService.load(identifiers: identifiers,
                                        at: "UCA")
        }

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        let identifiersAtStop: [String] = trains.map(\.train.trainID)
        #expect(Set(identifiersAtStop) == Set(identifiers))
    }
    @Test func singleTrainLoadLeavesOtherStopsAlone() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        let trainService = TrainService(fetchTrainProvider: TestAPIService(),
                                        writeTrainsProvider: testDB.cacheConnection,
                                        trainsStreamProvider: testDB.cacheConnection)
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        // A pull to refresh on one train says nothing about the others.
        try await trainService.load(identifier: "48-1",
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(Set(trains.map(\.train.trainID)) == Set(identifiers))
    }
    @Test func singleTrainLoadRemovesOnlyThatDepartedStop() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        let trainService = TrainService(
            fetchTrainProvider: TestFailingAPIService(failing: ["48-1"],
                                                      error: TestFailingAPIService.noStationFound(id: "UCA")),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        try await trainService.load(identifier: "48-1",
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(Set(trains.map(\.train.trainID)) == Set(identifiers).subtracting(["48-1"]))
    }
    @Test func singleTrainTransientFailureKeepsPersistedStop() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        let trainService = TrainService(
            fetchTrainProvider: TestFailingAPIService(failing: ["48-1"],
                                                      error: TestFailingAPIService.Failure.transient),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        try await trainService.load(identifier: "48-1",
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(trains.map(\.train.trainID).contains("48-1"))
    }
    @Test func transientFetchFailureKeepsPersistedStop() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        let identifiers = Station.ucaFixture.trainIdentifiers
        try await TrainService(fetchTrainProvider: TestAPIService(),
                               writeTrainsProvider: testDB.cacheConnection,
                               trainsStreamProvider: testDB.cacheConnection)
            .load(identifiers: identifiers,
                  at: "UCA")

        // 48-1 fails to fetch, but still stops at UCA as far as anyone knows.
        let trainService = TrainService(
            fetchTrainProvider: TestFailingAPIService(failing: ["48-1"],
                                                      error: TestFailingAPIService.Failure.transient),
            writeTrainsProvider: testDB.cacheConnection,
            trainsStreamProvider: testDB.cacheConnection
        )
        try await trainService.load(identifiers: identifiers,
                                    at: "UCA")

        let trains = try #require(
            try await trainService.trains(identifiers: identifiers,
                                          at: "UCA")
                .firstArrayFromStream()
        )

        #expect(trains.map(\.train.trainID).contains("48-1"))
    }
    @Test func predepartureTrainWithoutTimestampsIsStored() async throws {
        let testDB = try TestDatabase.make()
        defer { try? testDB.closeAndDelete() }
        try await testDB.runMigrations()

        // Predeparture runs report null createdAt and updatedAt.
        let date = iso8601("2026-10-04T15:00:00-04:00")
        let train = TrainAtStop(
            train: Train(routeName: "Empire Service",
                         trainNum: "235",
                         trainNumRaw: "235",
                         trainID: "235-4",
                         trainState: .predeparture,
                         createdAt: nil,
                         updatedAt: nil,
                         lastValTS: date),
            stop: Stop(code: "UCA",
                       schArr: date,
                       schDep: date)
        )
        try await testDB.cacheConnection.writeTrainAtStop([train],
                                                          at: "UCA",
                                                          keeping: ["235-4"])

        let trains = try #require(
            try await testDB.cacheConnection.trains(identifiers: ["235-4"],
                                                    at: "UCA")
                .firstArrayFromStream()
        )

        #expect(trains.map(\.train.trainID) == ["235-4"])
        #expect(trains.first?.train.createdAt == nil)
        #expect(trains.first?.train.updatedAt == nil)
    }
}
