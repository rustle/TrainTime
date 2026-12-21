import Amtrak
import Foundation
import Testing
@testable import TrainTime

// MARK: - Doubles

/// Hands out one stations stream and lets the test drive it.
private actor TestStationsStreamProvider: StationsStreamProvider {
    private var continuations: [AsyncThrowingStream<[TrainTime.Station], any Error>.Continuation] = []
    func stations() async throws -> any AsyncThrowingSendableSequence<[TrainTime.Station]> {
        let (stream, continuation) = AsyncThrowingStream<[TrainTime.Station], any Error>.makeStream()
        continuations.append(continuation)
        return stream
    }
    func yield(_ stations: [TrainTime.Station]) {
        for continuation in continuations {
            continuation.yield(stations)
        }
    }
}

private actor RecordingUserDataProvider: WriteUserDataForStationProvider {
    enum Failure: Error {
        case unavailable
    }
    private(set) var writes: [[StationUserDataChange]] = []
    /// Every call, including the ones that threw.
    private(set) var attempts = 0
    private var failing = false
    private var failuresLeft = 0
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []
    func fail(_ failing: Bool) {
        self.failing = failing
    }
    /// Fails the next write only.
    func failNext() {
        failuresLeft = 1
    }
    /// Makes writes wait for `release`, so a test can act while one is running.
    func hold() {
        holding = true
    }
    func release() {
        holding = false
        held.forEach { $0.resume() }
        held.removeAll()
    }
    func writeUserData(_ changes: [StationUserDataChange]) async throws {
        attempts += 1
        if holding {
            await withCheckedContinuation { held.append($0) }
        }
        // The database gives up on a cancelled write the same way.
        try Task.checkCancellation()
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw Failure.unavailable
        }
        guard !failing else {
            throw Failure.unavailable
        }
        writes.append(changes)
    }
}

/// Answers like `TestAPIService` until told to fail.
private actor SwitchableFetchAllStationsProvider: FetchAllStationsProvider {
    enum Failure: Error {
        case unavailable
    }
    private var failing = false
    func fail(_ failing: Bool) {
        self.failing = failing
    }
    func fetchStations() async throws -> [TrainTime.Station] {
        guard !failing else {
            throw Failure.unavailable
        }
        return try await TestAPIService().fetchStations()
    }
}

private struct NoopWriteStationsProvider: WriteStationsProvider {
    func writeStations(_: [TrainTime.Station]) async throws {}
}

/// Enough of a station component to satisfy the dependency; no test opens
/// a station.
private struct UnusedStationProviders: WriteStationProvider, StationStreamProvider, WriteTrainsProvider, TrainsStreamProvider {
    func writeStation(_: TrainTime.Station) async throws {}
    func station(code: String) async throws -> any AsyncThrowingSendableSequence<TrainTime.Station?> {
        AsyncThrowingStream<TrainTime.Station?, any Error> { $0.finish() }
    }
    func writeTrainAtStop(_: [TrainAtStop],
                          at stop: String,
                          keeping identifiers: Set<String>) async throws {}
    func writeTrainAtStop(_: TrainAtStop?,
                          identifier: String,
                          at stop: String) async throws {}
    func trains(identifiers: [String],
                at stop: String) async throws -> any AsyncThrowingSendableSequence<[TrainAtStop]> {
        AsyncThrowingStream<[TrainAtStop], any Error> { $0.finish() }
    }
}

// MARK: - Harness

@MainActor
private struct Harness {
    let streams = TestStationsStreamProvider()
    let writes = RecordingUserDataProvider()
    let fetchStations = SwitchableFetchAllStationsProvider()
    let state: StationListState
    init() {
        let apiService = TestAPIService()
        let providers = UnusedStationProviders()
        let component = StationListComponent(
            stationsService: StationsService(
                fetchAllStationsProvider: fetchStations,
                writeStationsProvider: NoopWriteStationsProvider(),
                stationsStreamProvider: streams,
                writeUserDataForStationProvider: writes
            ),
            logExportService: LogExportService()
        ) {
            StationComponent(
                stationService: StationService(fetchStationProvider: apiService,
                                               writeStationProvider: providers,
                                               stationStreamProvider: providers),
                trainService: TrainService(fetchTrainProvider: apiService,
                                           writeTrainsProvider: providers,
                                           trainsStreamProvider: providers,
                                           now: { .now }),
                calendar: .current,
                staleness: StalenessPolicy(staleAfter: StalenessPolicy.standardInterval,
                                           now: { .now })
            )
        }
        state = StationListState(component: component)
    }
    /// Starts observing and delivers `stations` as the database would.
    func start(with stations: [TrainTime.Station]) async throws {
        await state.dispatch(.load)
        await streams.yield(stations)
        #expect(await waitUntil {
            state.allRows.map(\.station.code) == stations.map(\.code)
        })
    }
    /// Sends the order that moving `code` by `delta` rows gives, the way a
    /// row's move actions do.
    func move(_ code: String,
              by delta: Int) {
        state.send(.setFavoriteOrder(favoriteCodes.moving(code, by: delta)))
    }
    func move(_ code: String,
              toIndex index: Int) {
        state.send(.setFavoriteOrder(favoriteCodes.moving(code, toIndex: index)))
    }
    var favoriteCodes: [String] {
        state.favoriteRows.map(\.station.code)
    }
    var otherCodes: [String] {
        state.otherRows.map(\.station.code)
    }
    func sortOrder(of code: String) -> Double? {
        state.favoriteRows.first { $0.station.code == code }?.station.favoriteSortOrder
    }
    /// Polls until `condition` holds or the timeout passes.
    @discardableResult
    func waitUntil(timeout: Duration = .seconds(5),
                   _ condition: @MainActor () async -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
    /// Long enough for the write debounce to have fired if it was going to.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(400))
    }
}

private func favorite(_ station: TrainTime.Station,
                      at sortOrder: Double?) -> TrainTime.Station {
    var station = station
    station.isFavorite = true
    station.favoriteSortOrder = sortOrder
    return station
}

private func change(_ code: String,
                    isFavorite: Bool? = true,
                    _ sortOrder: Double?) -> StationUserDataChange {
    StationUserDataChange(code: code,
                          isFavorite: isFavorite,
                          sortOrder: sortOrder)
}

// MARK: - Tests

@MainActor
struct StationListStateTests {
    @Test func rowsAreSplitIntoFavoritesAndTheRest() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       .nypFixture,
                                       .syrFixture])
        #expect(harness.favoriteCodes == ["UCA", "ROC"])
        #expect(harness.otherCodes == ["NYP", "SYR"])
    }
    @Test func dragToTopReordersAtOnceAndWritesOnlyTheMovedStation() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       favorite(.syrFixture, at: 2),
                                       .nypFixture])

        harness.state.send(.setFavoriteOrder(["SYR", "UCA", "ROC"]))

        #expect(harness.favoriteCodes == ["SYR", "UCA", "ROC"])
        #expect(harness.state.allRows.map(\.station.code) == ["SYR", "UCA", "ROC", "NYP"])
        #expect(harness.sortOrder(of: "SYR") == -1)
        #expect(await harness.waitUntil {
            await harness.writes.writes == [[change("SYR", -1)]]
        })
    }
    @Test func moveUpThenToBottomCoalesceIntoOneWrite() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       favorite(.syrFixture, at: 2)])

        harness.move("SYR", by: -1)
        #expect(harness.favoriteCodes == ["UCA", "SYR", "ROC"])
        #expect(harness.sortOrder(of: "SYR") == 0.5)

        // Uses the position SYR is about to get, not the one it had.
        harness.move("UCA", toIndex: 3)
        #expect(harness.favoriteCodes == ["SYR", "ROC", "UCA"])
        #expect(harness.sortOrder(of: "UCA") == 2)

        #expect(await harness.waitUntil {
            await harness.writes.writes.count == 1
        })
        #expect(Set(await harness.writes.writes.first ?? []) == [change("SYR", 0.5),
                                                                 change("UCA", 2)])
    }
    @Test func movingPastTheEndsDoesNothing() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1)])

        harness.move("UCA", by: -1)
        harness.move("UCA", toIndex: 0)
        harness.move("ROC", toIndex: 2)
        harness.state.send(.setFavoriteOrder([]))
        await harness.settle()

        #expect(harness.favoriteCodes == ["UCA", "ROC"])
        #expect(await harness.writes.writes.isEmpty)
    }
    @Test func favoritesWithoutPositionsAreReindexedOnFirstMove() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: nil),
                                       favorite(.rocFixture, at: nil),
                                       favorite(.syrFixture, at: nil)])

        harness.move("SYR", by: -1)

        #expect(harness.favoriteCodes == ["UCA", "SYR", "ROC"])
        #expect(await harness.waitUntil {
            await harness.writes.writes == [[change("UCA", 0),
                                             change("SYR", 1),
                                             change("ROC", 2)]]
        })
    }
    @Test func favoritingAppendsToTheEndOfTheFavorites() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       .nypFixture,
                                       .syrFixture])

        harness.state.send(.setFavorite(code: "NYP", isFavorite: true))

        #expect(harness.favoriteCodes == ["UCA", "ROC", "NYP"])
        #expect(harness.otherCodes == ["SYR"])
        #expect(harness.state.favoriteRows.last?.station.isFavorite == true)
        #expect(await harness.waitUntil {
            await harness.writes.writes == [[change("NYP", 2)]]
        })
    }
    @Test func unfavoritingReturnsTheStationToItsPlaceByName() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       .nypFixture,
                                       .syrFixture])

        harness.state.send(.setFavorite(code: "ROC", isFavorite: false))

        #expect(harness.favoriteCodes == ["UCA"])
        #expect(harness.otherCodes == ["NYP", "ROC", "SYR"])
        #expect(harness.state.otherRows[1].station.isFavorite == nil)
        #expect(await harness.waitUntil {
            await harness.writes.writes == [[change("ROC", isFavorite: nil, nil)]]
        })
    }
    @Test func databaseEchoOfMoveLeavesRowsAlone() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       .nypFixture])
        harness.move("ROC", by: -1)
        let rowsAfterMove = harness.state.allRows

        // The observation reports what was just written.
        await harness.streams.yield([favorite(.rocFixture, at: -1),
                                     favorite(.ucaFixture, at: 0),
                                     .nypFixture])
        await harness.settle()

        #expect(harness.state.allRows == rowsAfterMove)
        #expect(harness.favoriteCodes == ["ROC", "UCA"])
    }
    // MARK: - Actions
    @Test func repeatedSetFavoriteChangesNothingSecondTime() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       .nypFixture,
                                       .syrFixture])

        await harness.state.dispatch(.setFavorite(code: "NYP", isFavorite: true))
        let rows = harness.state.allRows
        await harness.state.dispatch(.setFavorite(code: "NYP", isFavorite: true))

        #expect(harness.state.allRows == rows)
        #expect(await harness.writes.writes == [[change("NYP", 1)]])
    }
    @Test func overlappingSetFavoritesEndWithLastValue() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       .nypFixture])

        // Neither waits for the other, as two quick taps wouldn't.
        let first = harness.state.send(.setFavorite(code: "NYP", isFavorite: true))
        let second = harness.state.send(.setFavorite(code: "NYP", isFavorite: false))
        #expect(harness.favoriteCodes == ["UCA"])
        await first.value
        await second.value

        #expect(harness.favoriteCodes == ["UCA"])
        #expect(harness.otherCodes == ["NYP"])
        #expect(await harness.writes.writes.last == [change("NYP", isFavorite: nil, nil)])
    }
    @Test func favoriteOrderIgnoresCodesThatAreNotFavorites() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       favorite(.rocFixture, at: 1),
                                       favorite(.syrFixture, at: 2),
                                       .nypFixture])

        // NYP isn't a favorite, XXX isn't a station, and UCA is left out.
        harness.state.send(.setFavoriteOrder(["SYR", "NYP", "XXX", "ROC"]))

        #expect(harness.favoriteCodes == ["SYR", "ROC", "UCA"])
        #expect(harness.otherCodes == ["NYP"])
    }
    @Test func failedFavoriteWriteRevertsAndIsRecordedUntilNextSuccess() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       .nypFixture])
        let observed = harness.state.allRows
        await harness.writes.fail(true)

        let write = harness.state.send(.setFavorite(code: "NYP", isFavorite: true))
        #expect(harness.favoriteCodes == ["UCA", "NYP"])
        await write.value

        #expect(harness.state.allRows == observed)
        #expect(harness.favoriteCodes == ["UCA"])
        #expect(harness.state.favoritesWriteFailed)

        await harness.writes.fail(false)
        await harness.state.dispatch(.setFavorite(code: "NYP", isFavorite: true))
        #expect(!harness.state.favoritesWriteFailed)
        #expect(harness.favoriteCodes == ["UCA", "NYP"])
    }
    @Test func laterActionDoesNotCancelRunningWrite() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       .nypFixture,
                                       .syrFixture])
        await harness.writes.hold()

        harness.state.send(.setFavorite(code: "NYP", isFavorite: true))
        try #require(await harness.waitUntil {
            await harness.writes.attempts == 1
        })
        let second = harness.state.send(.setFavorite(code: "SYR", isFavorite: true))
        await harness.writes.release()
        await second.value

        #expect(!harness.state.favoritesWriteFailed)
        #expect(harness.favoriteCodes == ["UCA", "NYP", "SYR"])
        #expect(await harness.writes.writes.map { $0.map(\.code) } == [["NYP"], ["SYR"]])
    }
    @Test func failedWriteIsRetriedWithChangesMadeWhileItRan() async throws {
        let harness = Harness()
        try await harness.start(with: [favorite(.ucaFixture, at: 0),
                                       .nypFixture,
                                       .syrFixture])
        await harness.writes.hold()
        await harness.writes.failNext()

        harness.state.send(.setFavorite(code: "NYP", isFavorite: true))
        try #require(await harness.waitUntil {
            await harness.writes.attempts == 1
        })
        let second = harness.state.send(.setFavorite(code: "SYR", isFavorite: true))
        await harness.writes.release()
        await second.value

        #expect(!harness.state.favoritesWriteFailed)
        #expect(harness.favoriteCodes == ["UCA", "NYP", "SYR"])
        #expect(await harness.writes.writes.map { $0.map(\.code) } == [["NYP", "SYR"]])
    }
    @Test func revertAndSyncOfSameValueGiveSameState() async throws {
        let stations = [favorite(.ucaFixture, at: 0),
                        .nypFixture]

        // A write fails and the store goes back to what is stored.
        let reverted = Harness()
        try await reverted.start(with: stations)
        await reverted.writes.fail(true)
        await reverted.state.dispatch(.setFavorite(code: "NYP", isFavorite: true))

        // A write lands, then another device undoes it and the sync arrives.
        let synced = Harness()
        try await synced.start(with: stations)
        await synced.state.dispatch(.setFavorite(code: "NYP", isFavorite: true))
        await synced.streams.yield(stations)
        #expect(await synced.waitUntil {
            synced.favoriteCodes == ["UCA"]
        })

        #expect(reverted.state.allRows == synced.state.allRows)
        #expect(reverted.state.favoriteRows == synced.state.favoriteRows)
        #expect(reverted.state.otherRows == synced.state.otherRows)
    }
    @Test func failedLoadIsRecordedUntilNextSuccess() async throws {
        let harness = Harness()
        await harness.fetchStations.fail(true)

        #expect(!harness.state.hasLoaded)
        await harness.state.dispatch(.load)
        #expect(harness.state.loadFailed)
        // A failed load has still finished.
        #expect(harness.state.hasLoaded)
        #expect(!harness.state.isLoading)

        await harness.fetchStations.fail(false)
        await harness.state.dispatch(.load)
        #expect(!harness.state.loadFailed)
    }
    @Test func queryIsSetBeforeSendReturns() async throws {
        let harness = Harness()
        try await harness.start(with: [.ucaFixture, .nypFixture])

        harness.state.send(.setQuery("utica"))
        #expect(harness.state.query == "utica")

        harness.state.send(.submitQuery)
        #expect(await harness.waitUntil {
            harness.state.filteredRows?.map(\.station.code) == ["UCA"]
        })
    }
}

struct FavoriteOrderHelperTests {
    @Test func movingStopsAtBothEnds() {
        let codes = ["UCA", "ROC", "SYR"]
        #expect(codes.moving("SYR", by: -1) == ["UCA", "SYR", "ROC"])
        #expect(codes.moving("UCA", by: -1) == codes)
        #expect(codes.moving("SYR", by: 1) == codes)
        #expect(codes.moving("UCA", toIndex: 3) == ["ROC", "SYR", "UCA"])
        #expect(codes.moving("SYR", toIndex: 0) == ["SYR", "UCA", "ROC"])
        #expect(codes.moving("NYP", by: 1) == codes)
    }
    @Test func movedElementsAreFewestThatExplainNewOrder() {
        let codes = ["UCA", "ROC", "SYR", "NYP"]
        #expect(codes.elementsMoved(from: codes).isEmpty)
        #expect(["NYP", "UCA", "ROC", "SYR"].elementsMoved(from: codes) == ["NYP"])
        #expect(["ROC", "SYR", "NYP", "UCA"].elementsMoved(from: codes) == ["UCA"])
        #expect(["UCA", "SYR", "ROC", "NYP"].elementsMoved(from: codes).count == 1)
        #expect(["NYP", "SYR", "ROC", "UCA"].elementsMoved(from: codes).count == 3)
    }
}
