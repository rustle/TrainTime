import Foundation
import SentrySwift

/// Sends crashes, errors, traces and logs to Sentry.
struct ErrorReportingService: Sendable {
    struct Configuration: Sendable {
        /// A DSN only lets a client send events, not a secret.
        static let productionDSN = "https://c7b8a360f69a6094394319ba8e85a1e8@o4512618990534656.ingest.us.sentry.io/4512651527127040"
        let dsn: String
        let environment: String
        let tracesSampleRate: Double
        /// Share of sessions recorded from the start. A session with an error
        /// is always recorded.
        let replaySessionSampleRate: Float
    }

    /// Nothing is reported without a configuration.
    let configuration: Configuration?

    /// Call once, on the main thread, as early in launch as possible.
    @MainActor
    func start() {
        guard let configuration else {
            return
        }
        SentrySDK.start { options in
            options.dsn = configuration.dsn
            options.environment = configuration.environment
            options.tracesSampleRate = NSNumber(value: configuration.tracesSampleRate)
            // Keep trace headers off requests to servers that are not ours.
            options.tracePropagationTargets = []
            // The app retries a failed request. Reporting each one would turn
            // an API outage into a flood of events and replays.
            options.enableCaptureFailedRequests = false
#if os(iOS)
            // Replay masks text and images by default.
            options.sessionReplay.onErrorSampleRate = 1.0
            options.sessionReplay.sessionSampleRate = configuration.replaySessionSampleRate
#endif
        }
    }
}
