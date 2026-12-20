import Foundation

///
struct TrainAtStop: Codable, Sendable, Equatable, CustomDebugStringConvertible {
    ///
    let train: Train
    ///
    let stop: Stop
    /// When this call was last fetched from the API, which is not when the
    /// train last reported. Nil when that was never recorded.
    var fetchedAt: Date?
    ///
    var debugDescription: String {
        JSONEncoder.jsonDebugDescription(for: self) ?? "TrainAtStop"
    }
}
