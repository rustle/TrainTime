import SwiftUI

/// Sends actions to a station screen's store without exposing the store.
/// Returns when the effect finishes, so `refreshable` can await it.
///
/// This is a type and not a bare closure because closures can't be compared.
/// SwiftUI would treat every render as a change and update every view that
/// reads it.
struct StationDispatch: Equatable, Sendable {
    static func == (lhs: StationDispatch,
                    rhs: StationDispatch) -> Bool {
        lhs.storeID == rhs.storeID
    }
    /// Stays unique while this value exists, because `send` retains the store.
    private let storeID: ObjectIdentifier?
    private let send: @MainActor (StationAction) async -> Void
    /// Does nothing, which is what previews want.
    init() {
        storeID = nil
        send = { _ in }
    }
    init(_ state: StationViewState) {
        storeID = ObjectIdentifier(state)
        send = { await state.dispatch($0) }
    }
    @MainActor
    func callAsFunction(_ action: StationAction) async {
        await send(action)
    }
}

extension EnvironmentValues {
    @Entry var dispatchStationAction = StationDispatch()
}
