import Foundation
import GRDB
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

    /// Reports a failure to load the app. An expected failure, such as the
    /// network being down or the database being busy, is only logged. Any
    /// other failure is also captured as an issue.
    func appLoadFailed(_ loadError: TrainTimeAppState.LoadError,
                       isExpected: Bool) {
        guard configuration != nil else {
            return
        }
        let kind: String
        let error: any Error
        switch loadError {
        case .transient(let underlying):
            (kind, error) = ("transient", underlying)
        case .corruptCache(let underlying):
            (kind, error) = ("corruptCache", underlying)
        case .corruptUserData(let underlying):
            (kind, error) = ("corruptUserData", underlying)
        case .fatal(let underlying):
            (kind, error) = ("fatal", underlying)
        }
        // Report the cause, not the wrapper. Every wrapper looks the same to
        // Sentry, so unrelated failures would share one issue.
        let cause = (error as? DatabaseSetupError)?.underlying ?? error
        let bridged = cause as NSError
        // A full description can hold SQL and file paths. The domain, the
        // code and the SQLite message cannot.
        var attributes: [String: any SentryAttributeValue] = [
            "kind": kind,
            "domain": bridged.domain,
            "code": bridged.code,
        ]
        if let message = (cause as? DatabaseError)?.message {
            attributes["message"] = message
        }
        SentrySDK.logger.error("App load failed", attributes: attributes)
        guard !isExpected else {
            return
        }
        let message = (cause as? DatabaseError)?.message
        let sanitized = NSError(domain: bridged.domain,
                                code: bridged.code,
                                userInfo: message.map { [NSLocalizedDescriptionKey: $0] })
        SentrySDK.capture(error: sanitized) { scope in
            scope.setTag(value: kind, key: "load_failure.kind")
            scope.setFingerprint(["app-load-failed", kind, bridged.domain, String(bridged.code)])
        }
    }
}
