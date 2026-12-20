import SwiftUI

/// Sends actions to the station list's store without exposing the store.
///
/// This is a type and not a bare closure because closures can't be compared.
/// SwiftUI would treat every render as a change and update every view that
/// reads it.
struct StationListDispatch: Equatable, Sendable {
    static func == (lhs: StationListDispatch,
                    rhs: StationListDispatch) -> Bool {
        lhs.storeID == rhs.storeID
    }
    /// Stays unique while this value exists, because `sender` retains the store.
    private let storeID: ObjectIdentifier?
    private let sender: @MainActor (StationListAction) -> Task<Void, Never>
    /// Does nothing, which is what previews want.
    init() {
        storeID = nil
        sender = { _ in Task {} }
    }
    init(_ state: StationListState) {
        storeID = ObjectIdentifier(state)
        sender = { state.send($0) }
    }
    /// Applies the action's state change before returning. For buttons and
    /// bindings, which can't wait.
    @MainActor
    @discardableResult
    func send(_ action: StationListAction) -> Task<Void, Never> {
        sender(action)
    }
    /// Returns when the action's effect finishes, so `refreshable` can await it.
    @MainActor
    func callAsFunction(_ action: StationListAction) async {
        await sender(action).value
    }
}

extension EnvironmentValues {
    @Entry var dispatchStationListAction = StationListDispatch()
}
