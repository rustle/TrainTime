import Amtrak
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import TrainTime

// MARK: - Doubles

/// Hands out one station stream per request and lets the test drive it.
private actor TestStationStreamProvider: StationStreamProvider {
    enum Failure: Error {
        case unavailable
    }
    private var continuations: [AsyncThrowingStream<TrainTime.Station?, any Error>.Continuation] = []
    var requestCount: Int {
        continuations.count
    }
    func station(code: String) async throws -> any AsyncThrowingSendableSequence<TrainTime.Station?> {
        let (stream, continuation) = AsyncThrowingStream<TrainTime.Station?, any Error>.makeStream()
        continuations.append(continuation)
        return stream
    }
    func yield(_ station: TrainTime.Station?) {
        for continuation in continuations {
            continuation.yield(station)
        }
    }
    /// Ends every stream handed out so far with an error.
    func fail() {
        for continuation in continuations {
            continuation.finish(throwing: Failure.unavailable)
        }
    }
}

/// Hands out one trains stream per request, records every request, and lets
/// the test drive any of the streams it has handed out.
private actor TestTrainsStreamProvider: TrainsStreamProvider {
    struct Request: Equatable {
        let identifiers: [String]
        let stop: String
    }
    enum Failure: Error {
        case unavailable
    }
    private(set) var requests: [Request] = []
    private var continuations: [AsyncThrowingStream<[TrainAtStop], any Error>.Continuation] = []
    private var failNextRequest = false
    func failNext() {
        failNextRequest = true
    }
    func trains(identifiers: [String],
                at stop: String) async throws -> any AsyncThrowingSendableSequence<[TrainAtStop]> {
        if failNextRequest {
            failNextRequest = false
            throw Failure.unavailable
        }
        requests.append(Request(identifiers: identifiers,
                                stop: stop))
        let (stream, continuation) = AsyncThrowingStream<[TrainAtStop], any Error>.makeStream()
        continuations.append(continuation)
        return stream
    }
    func yield(_ trains: [TrainAtStop],
               toRequest index: Int) {
        continuations[index].yield(trains)
    }
}

/// Answers with `station` until told to fail.
private actor TestFetchStationProvider: FetchStationProvider {
    let station: TrainTime.Station
    /// Every call, including the ones that threw.
    private(set) var attempts = 0
    private var failuresLeft = 0
    private var error: any Error = TestFailingAPIService.Failure.transient
    init(station: TrainTime.Station) {
        self.station = station
    }
    /// Fails the next `count` calls with `error`.
    func failNext(_ count: Int,
                  with error: any Error = TestFailingAPIService.Failure.transient) {
        failuresLeft = count
        self.error = error
    }
    func fetchStation(code: String) async throws -> TrainTime.Station {
        attempts += 1
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw error
        }
        return station
    }
}

/// Answers like `TestAPIService` until told to fail some trains.
private actor SwitchableFetchTrainProvider: FetchTrainProvider {
    private var failing: Set<String> = []
    private var error: any Error = TestFailingAPIService.Failure.transient
    private let wrapped = TestAPIService()
    func fail(_ identifiers: Set<String>,
              with error: any Error = TestFailingAPIService.Failure.transient) {
        failing = identifiers
        self.error = error
    }
    func fetchTrain(identifier: String,
                    at stop: String) async throws -> TrainAtStop {
        guard !failing.contains(identifier) else {
            throw error
        }
        return try await wrapped.fetchTrain(identifier: identifier,
                                            at: stop)
    }
}

private struct NoopWriteStationProvider: WriteStationProvider {
    func writeStation(_: TrainTime.Station) async throws {}
}

/// Records the `keeping:` set of every write so a test can see which list a
/// load ran against.
private actor RecordingWriteTrainsProvider: WriteTrainsProvider {
    private(set) var kept: [Set<String>] = []
    func writeTrainAtStop(_: [TrainAtStop],
                          at stop: String,
                          keeping identifiers: Set<String>) async throws {
        kept.append(identifiers)
    }
    /// The single-train writes, as `(identifier, stop)`.
    private(set) var singles: [(String, String)] = []
    func writeTrainAtStop(_: TrainAtStop?,
                          identifier: String,
                          at stop: String) async throws {
        singles.append((identifier, stop))
    }
}

// MARK: - Harness

@MainActor
private struct Harness {
    let stationStreams = TestStationStreamProvider()
    let trainsStreams = TestTrainsStreamProvider()
    let writeTrains = RecordingWriteTrainsProvider()
    let fetchTrain = SwitchableFetchTrainProvider()
    let fetchStation: TestFetchStationProvider
    let state: StationViewState
    /// - Parameters:
    ///   - station: What the view starts with, as if handed over from the list.
    ///   - refreshedStation: What a `refreshStation: true` load fetches.
    init(station: TrainTime.Station = .ucaFixture,
         refreshedStation: TrainTime.Station = .ucaFixture) {
        let fetchStation = TestFetchStationProvider(station: refreshedStation)
        self.fetchStation = fetchStation
        let component = StationComponent(
            stationService: StationService(
                fetchStationProvider: fetchStation,
                writeStationProvider: NoopWriteStationProvider(),
                stationStreamProvider: stationStreams
            ),
            trainService: TrainService(
                fetchTrainProvider: fetchTrain,
                writeTrainsProvider: writeTrains,
                trainsStreamProvider: trainsStreams,
                now: { .now }
            ),
            calendar: .current,
            staleness: StalenessPolicy(staleAfter: StalenessPolicy.standardInterval,
                                       now: { .now })
        )
        state = StationViewState(station: station,
                                 component: component)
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
    /// Gives the observation tasks a moment to publish anything they hold.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(100))
    }
}

private let train48AtUCA = TrainAtStop(
    train: .train48Fixture,
    stop: [Stop].train48StopsFixture.first { $0.code == "UCA" }!,
    fetchedAt: .now
)

// MARK: - Tests

@MainActor
struct StationViewStateTests {
    @Test func loadObservesTheStationAndItsTrainList() async throws {
        let harness = Harness()

        await harness.state.dispatch(.load)

        #expect(await harness.trainsStreams.requests == [
            .init(identifiers: TrainTime.Station.ucaFixture.trainIdentifiers,
                  stop: "UCA"),
        ])
        await harness.trainsStreams.yield([train48AtUCA],
                                          toRequest: 0)
        #expect(await harness.waitUntil {
            harness.state.trains.map(\.train.trainID) == ["48-1"]
        })
    }
    @Test func changedTrainListRebuildsTheObservationAndDropsTheOldStream() async throws {
        let harness = Harness()
        await harness.state.dispatch(.load)

        // The station observation reports a new list.
        await harness.stationStreams.yield(TrainTime.Station(code: "UCA",
                                                   trainIdentifiers: ["48-1"]))
        #expect(await harness.waitUntil {
            await harness.trainsStreams.requests.count == 2
        })
        #expect(await harness.trainsStreams.requests[1] == .init(identifiers: ["48-1"],
                                                                  stop: "UCA"))
        #expect(harness.state.station.trainIdentifiers == ["48-1"])

        // A value from the superseded stream must not reach the view.
        await harness.trainsStreams.yield([train48AtUCA],
                                          toRequest: 0)
        await harness.settle()
        #expect(harness.state.trains.isEmpty)

        // A value from the replacement does.
        await harness.trainsStreams.yield([train48AtUCA],
                                          toRequest: 1)
        #expect(await harness.waitUntil {
            harness.state.trains.map(\.train.trainID) == ["48-1"]
        })
    }
    @Test func unchangedTrainListIsNotObservedTwice() async throws {
        let harness = Harness()
        await harness.state.dispatch(.load)

        await harness.stationStreams.yield(.ucaFixture)
        await harness.stationStreams.yield(.ucaFixture)
        await harness.settle()

        #expect(await harness.trainsStreams.requests.count == 1)
    }
    @Test func refreshLoadsAgainstTheFetchedListNotTheOldOne() async throws {
        let refreshed = TrainTime.Station(code: "UCA",
                                trainIdentifiers: ["48-1", "63-2"])
        let harness = Harness(refreshedStation: refreshed)

        await harness.state.dispatch(.refreshStation)

        // The observation follows the fetched list without waiting for the
        // station observation to deliver it.
        #expect(await harness.trainsStreams.requests.last == .init(identifiers: ["48-1", "63-2"],
                                                                    stop: "UCA"))
        // And the trains load keeps exactly that list, not the stale one.
        #expect(await harness.writeTrains.kept == [Set(["48-1", "63-2"])])
    }
    @Test func failedObservationReleasesItsClaimSoTheNextLoadRetries() async throws {
        let harness = Harness()
        await harness.trainsStreams.failNext()

        // The failure is logged, not thrown, so the view keeps working.
        await harness.state.dispatch(.load)
        #expect(await harness.trainsStreams.requests.isEmpty)

        await harness.state.dispatch(.load)
        #expect(await harness.trainsStreams.requests.count == 1)
    }
    @Test func failedStationObservationIsRebuiltByTheNextLoad() async throws {
        let harness = Harness()
        await harness.state.dispatch(.load)
        #expect(await harness.stationStreams.requestCount == 1)

        await harness.stationStreams.fail()
        await harness.state.dispatch(.load)

        #expect(await harness.stationStreams.requestCount == 2)
        // And the new observation is live: a changed list still rebuilds trains.
        await harness.stationStreams.yield(TrainTime.Station(code: "UCA",
                                                   trainIdentifiers: ["48-1"]))
        #expect(await harness.waitUntil {
            await harness.trainsStreams.requests.count == 2
        })
    }
    @Test func nilStationKeepsTheObservationAlive() async throws {
        let harness = Harness()
        await harness.state.dispatch(.load)

        // A stations refresh can briefly delete the row.
        await harness.stationStreams.yield(nil)
        await harness.settle()
        #expect(harness.state.station == .ucaFixture)

        // When it comes back with a new list the observation must still follow it.
        await harness.stationStreams.yield(TrainTime.Station(code: "UCA",
                                                   trainIdentifiers: ["48-1"]))
        #expect(await harness.waitUntil {
            await harness.trainsStreams.requests.count == 2
        })
        #expect(harness.state.station.trainIdentifiers == ["48-1"])
    }
    @Test func refreshTrainWritesThatTrainOnly() async throws {
        let harness = Harness()

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))

        let singles = await harness.writeTrains.singles
        #expect(singles.map(\.0) == ["48-1"])
        #expect(singles.map(\.1) == ["UCA"])
        #expect(await harness.writeTrains.kept.isEmpty)
    }
    @Test func refreshTrainWorksWithoutListedRow() async throws {
        let harness = Harness(station: TrainTime.Station(code: "UCA",
                                                         trainIdentifiers: []))
        #expect(harness.state.trains.isEmpty)

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))

        #expect(await harness.writeTrains.singles.map(\.0) == ["48-1"])
    }
    @Test func refreshOfUnlistedTrainPublishesTheFetchedRow() async throws {
        let harness = Harness(station: TrainTime.Station(code: "UCA",
                                                         trainIdentifiers: []))
        let id = TrainRow(trainAtStop: train48AtUCA).id
        #expect(harness.state.unlistedRow(id: id) == nil)

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))

        #expect(harness.state.row(id: id) == nil)
        let row = try #require(harness.state.unlistedRow(id: id))
        #expect(row.train.trainID == "48-1")
        #expect(row.fetchedAt != nil)
    }
    @Test func refreshOfListedTrainIsLeftToTheObservation() async throws {
        let harness = Harness()

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))

        #expect(harness.state.unlistedRow(id: TrainRow(trainAtStop: train48AtUCA).id) == nil)
    }
    @Test func cancelledTrainRefreshIsNotRecordedAsFailure() async throws {
        let harness = Harness()
        await harness.fetchTrain.fail(["48-1"],
                                      with: URLError(.cancelled))

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))

        #expect(harness.state.failedTrainIDs.isEmpty)
    }
    @Test func failedTrainRefreshIsRecordedUntilItSucceeds() async throws {
        let harness = Harness()
        await harness.fetchTrain.fail(["48-1"])

        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))
        #expect(harness.state.failedTrainIDs == ["48-1"])
        #expect(!harness.state.stationRefreshFailed)
        #expect(await harness.writeTrains.singles.isEmpty)

        await harness.fetchTrain.fail([])
        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))
        #expect(harness.state.failedTrainIDs.isEmpty)
    }
    @Test func stationLoadClearsFailureOfTrainItUpdates() async throws {
        let harness = Harness()
        await harness.fetchTrain.fail(["48-1"])
        await harness.state.dispatch(.refreshTrain(trainID: "48-1"))
        #expect(harness.state.failedTrainIDs == ["48-1"])

        await harness.fetchTrain.fail([])
        await harness.state.dispatch(.load)
        #expect(harness.state.failedTrainIDs.isEmpty)
    }
    @Test func stationRefreshFailsOnlyWhenEveryTrainFails() async throws {
        let harness = Harness()

        // Some trains failing leaves them to age, it doesn't fail the station.
        await harness.fetchTrain.fail(["48-1"])
        await harness.state.dispatch(.refreshStation)
        #expect(!harness.state.stationRefreshFailed)
        #expect(harness.state.failedTrainIDs.isEmpty)

        await harness.fetchTrain.fail(Set(TrainTime.Station.ucaFixture.trainIdentifiers))
        await harness.state.dispatch(.refreshStation)
        #expect(harness.state.stationRefreshFailed)

        await harness.fetchTrain.fail([])
        await harness.state.dispatch(.refreshStation)
        #expect(!harness.state.stationRefreshFailed)
    }
    @Test func transientStationFetchFailureIsRetried() async throws {
        let refreshed = TrainTime.Station(code: "UCA",
                                          trainIdentifiers: ["48-1", "63-2"])
        let harness = Harness(refreshedStation: refreshed)
        await harness.fetchStation.failNext(2)

        await harness.state.dispatch(.refreshStation)

        #expect(await harness.fetchStation.attempts == 3)
        #expect(!harness.state.stationRefreshFailed)
        #expect(await harness.writeTrains.kept == [Set(["48-1", "63-2"])])
    }
    @Test func failedStationFetchStillRefreshesTheKnownTrains() async throws {
        let refreshed = TrainTime.Station(code: "UCA",
                                          trainIdentifiers: ["48-1", "63-2"])
        let harness = Harness(refreshedStation: refreshed)
        // Not worth another attempt, so it fails on the first.
        await harness.fetchStation.failNext(1,
                                            with: AmtrakClientError.noStationFound(id: "UCA"))

        await harness.state.dispatch(.refreshStation)

        #expect(await harness.fetchStation.attempts == 1)
        // The trains load ran against the list the view already had.
        #expect(await harness.writeTrains.kept == [Set(TrainTime.Station.ucaFixture.trainIdentifiers)])
        #expect(harness.state.stationRefreshFailed)

        await harness.state.dispatch(.refreshStation)
        #expect(!harness.state.stationRefreshFailed)
    }
    @Test func loadIsMarkedFinishedOnceItEnds() async throws {
        let harness = Harness()
        #expect(!harness.state.hasLoaded)
        #expect(!harness.state.isLoading)

        await harness.state.dispatch(.load)

        #expect(harness.state.hasLoaded)
        #expect(!harness.state.isLoading)
    }
    @Test func trainThatFailsWithNoRowIsCountedAsMissing() async throws {
        let harness = Harness()
        await harness.fetchTrain.fail(["48-1"])

        await harness.state.dispatch(.load)
        #expect(harness.state.missingTrainCount == 1)

        // A stored row for the train stands in for it, however old.
        await harness.trainsStreams.yield([train48AtUCA],
                                          toRequest: 0)
        #expect(await harness.waitUntil {
            harness.state.missingTrainCount == 0
        })

        await harness.fetchTrain.fail([])
        await harness.state.dispatch(.load)
        #expect(harness.state.missingTrainCount == 0)
    }
}

// MARK: - Navigation

@MainActor
@Observable
private final class Navigation {
    var path = NavigationPath()
}

private struct StationHost: View {
    @Bindable var navigation: Navigation
    let state: StationViewState
    let defaults: UserDefaults
    var body: some View {
        NavigationStack(path: $navigation.path) {
            StationView(state: state)
        }
            .defaultAppStorage(defaults)
    }
}

/// Puts the real station view on screen, since only a live navigation stack
/// shows whether an open detail survives a refresh.
@MainActor
private struct NavigationHarness {
    let harness = Harness()
    let navigation = Navigation()
    let window: UIWindow
    init(mode: StationViewMode) throws {
        let suiteName = "StationNavigationTests.\(mode.rawValue)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(mode.rawValue,
                     forKey: "StationViewMode")
        let scene = try #require(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: StationHost(navigation: navigation,
                                  state: harness.state,
                                  defaults: defaults)
        )
        window.makeKeyAndVisible()
    }
    private var navigationController: UINavigationController? {
        func find(_ controller: UIViewController?) -> UINavigationController? {
            guard let controller else {
                return nil
            }
            if let navigation = controller as? UINavigationController {
                return navigation
            }
            return controller.children.lazy.compactMap(find).first
        }
        return find(window.rootViewController)
    }
    /// How many screens UIKit has on the stack, the station included.
    var screenCount: Int {
        navigationController?.viewControllers.count ?? 0
    }
    /// How many rows the top screen's list has, which shows whether an open
    /// detail picked up a change.
    var topListItemCount: Int {
        func find(_ view: UIView?) -> UICollectionView? {
            guard let view else {
                return nil
            }
            if let list = view as? UICollectionView {
                return list
            }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let list = find(navigationController?.topViewController?.view) else {
            return 0
        }
        return (0..<list.numberOfSections).reduce(0) { count, section in
            count + list.numberOfItems(inSection: section)
        }
    }
    /// Shows `train` at the station and opens its detail.
    func openDetail(of train: TrainAtStop) async throws {
        try #require(await harness.waitUntil {
            await harness.trainsStreams.requests.count == 1
        })
        await harness.trainsStreams.yield([train],
                                          toRequest: 0)
        try #require(await harness.waitUntil {
            harness.state.trains.count == 1
        })
        navigation.path.append(TrainDestination(row: harness.state.trains[0]))
        try #require(await harness.waitUntil {
            screenCount == 2
        })
        // Let the push finish before anything changes underneath it.
        try await Task.sleep(for: .seconds(1))
    }
    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
@Suite(.serialized)
struct StationNavigationTests {
    @Test(arguments: StationViewMode.allCases)
    func detailStaysOpenWhenDelayMovesTrainToAnotherDay(mode: StationViewMode) async throws {
        let host = try NavigationHarness(mode: mode)
        defer { host.close() }
        try await host.openDetail(of: train48AtUCA)
        let day = host.harness.state.timeline.days.first?.id
        let itemCount = host.topListItemCount
        try #require(itemCount > 0)

        let stop = train48AtUCA.stop
        let delayed = TrainAtStop(
            train: train48AtUCA.train,
            stop: Stop(code: stop.code,
                       schArr: stop.schArr,
                       schDep: stop.schDep,
                       dep: stop.schDep.addingTimeInterval(24 * 60 * 60)),
            fetchedAt: .now
        )
        await host.harness.trainsStreams.yield([delayed],
                                               toRequest: 0)
        try #require(await host.harness.waitUntil {
            host.harness.state.trains.first?.stop == delayed.stop
        })
        try await Task.sleep(for: .seconds(1))

        #expect(host.harness.state.timeline.days.first?.id != day)
        // The delayed stop reports no arrival, so its row leaves the detail.
        #expect(host.topListItemCount == itemCount - 1)
        #expect(host.navigation.path.count == 1)
        #expect(host.screenCount == 2)
    }
    @Test(arguments: StationViewMode.allCases)
    func detailStaysOpenWhenLastTrainIsNoLongerListed(mode: StationViewMode) async throws {
        let host = try NavigationHarness(mode: mode)
        defer { host.close() }
        try await host.openDetail(of: train48AtUCA)
        let itemCount = host.topListItemCount
        try #require(itemCount > 0)

        await host.harness.trainsStreams.yield([],
                                               toRequest: 0)
        try #require(await host.harness.waitUntil {
            host.harness.state.trains.isEmpty
        })
        try await Task.sleep(for: .seconds(1))

        #expect(host.navigation.path.count == 1)
        #expect(host.screenCount == 2)
        // Everything that was there, plus the notice.
        #expect(host.topListItemCount == itemCount + 1)
    }
    @Test func openDetailShowsFailedRefresh() async throws {
        let host = try NavigationHarness(mode: .list)
        defer { host.close() }
        try await host.openDetail(of: train48AtUCA)
        let itemCount = host.topListItemCount
        try #require(itemCount > 0)

        await host.harness.fetchTrain.fail(["48-1"])
        await host.harness.state.dispatch(.refreshTrain(trainID: "48-1"))
        #expect(host.harness.state.failedTrainIDs == ["48-1"])
        #expect(await host.harness.waitUntil {
            host.topListItemCount == itemCount + 1
        })
    }
}
