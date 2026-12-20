/// Everything a user can ask of the station list.
///
/// Actions that change state carry the value the user asked for, never a
/// verb like "toggle". Two of them can be in flight at once, and a final
/// value means the last one to land wins and a repeat changes nothing.
enum StationListAction: Sendable, Equatable {
    /// Shows what is stored and refetches the stations.
    case load
    case setFavorite(code: String, isFavorite: Bool)
    /// The favorites in the order the user now wants, by station code. The
    /// whole order and not a move, since offsets only mean something against
    /// the list the gesture happened on.
    case setFavoriteOrder([String])
    case setQuery(String)
    /// Searches now and doesn't wait for typing to pause.
    case submitQuery
}
