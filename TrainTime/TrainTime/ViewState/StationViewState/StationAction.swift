/// Everything a user can ask of the station screen and the screens it opens.
enum StationAction: Sendable, Equatable {
    /// Shows what is stored and refetches the trains already known.
    case load
    /// Refetches the station, then the trains it lists.
    case refreshStation
    /// Refetches one train's call at this station. Takes `Train.trainID` and
    /// not `TrainRow.ID`, so it works after the station stops listing the
    /// train and there is no row left to look up.
    case refreshTrain(trainID: String)
}
