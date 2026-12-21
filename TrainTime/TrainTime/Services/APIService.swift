import Amtrak
import Foundation

extension APIService {
    /// Whether a failed fetch might succeed if tried again. A response that
    /// can't be decoded, a "not found" answer and a request the server
    /// rejects will fail the same way next time.
    static func isTransient(_ error: any Error) -> Bool {
        if error is CancellationError || error is DecodingError || error is AmtrakClientError {
            return false
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return true
        }
        if nsError.code == NSURLErrorCancelled {
            return false
        }
        // `AmtrakClientConfig.defaultFetch` puts the HTTP status of a
        // rejected request under this key.
        if let status = nsError.userInfo["statusCode"] as? Int {
            return status == 408 || status == 429 || status >= 500
        }
        return true
    }
}

final class APIService: Sendable {
    private let client = AmtrakClient()
    func fetchStations() async throws -> [Station] {
        try await client.fetchAllStations().values.map(Station.init(stationMetadata:))
    }
    func fetchStation(code: String) async throws -> Station {
        Station(stationMetadata: try await client.fetchStation(id: code))
    }
    func fetchTrain(identifier: String,
                    at stop: String) async throws -> TrainAtStop {
        let train = try await client.fetchTrain(id: identifier)
        guard let station = train.stations.first(where: { $0.code == stop }) else {
            throw AmtrakClientError.noStationFound(id: stop)
        }
        return TrainAtStop(train: Train(train: train),
                           stop: Stop(station: station))
    }
}
