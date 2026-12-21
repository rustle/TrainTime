import Amtrak
import Foundation
import Testing
@testable import TrainTime

@MainActor
final class Counter {
    var value: Int = 0
    @discardableResult
    func increment() -> Int {
        value += 1
        return value
    }
}

struct RetryTests {
    @Test func succeedsOnFirstAttempt() async throws {
        let result = try await withRetry(attempts: 3,
                                         initialBackoff: .zero) { _ in
            42
        }
        #expect(result == 42)
    }

    @Test func succeedsOnSecondAttempt() async throws {
        let counter = Counter()
        let result = try await withRetry(attempts: 3,
                                         initialBackoff: .zero) { _ in
            let value = await counter.increment()
            if value < 2 {
                throw TestError()
            }
            return value
        }
        #expect(result == 2)
        #expect(await counter.value == 2)
    }

    @Test func succeedsOnThirdAttempt() async throws {
        let counter = Counter()
        let result = try await withRetry(attempts: 3,
                                         initialBackoff: .zero) { _ in
            let value = await counter.increment()
            if value < 3 {
                throw TestError()
            }
            return value
        }
        #expect(result == 3)
        #expect(await counter.value == 3)
    }

    @Test func zeroAttemptsRunsOperationOnce() async throws {
        let counter = Counter()
        await #expect(throws: TestError.self) {
            try await withRetry(attempts: 0,
                                initialBackoff: .zero) { _ in
                await counter.increment()
                throw TestError()
            }
        }
        #expect(await counter.value == 1)
    }

    @Test func negativeAttemptsRunsOperationOnce() async throws {
        let counter = Counter()
        await #expect(throws: TestError.self) {
            try await withRetry(attempts: -1,
                                initialBackoff: .zero) { _ in
                await counter.increment()
                throw TestError()
            }
        }
        #expect(await counter.value == 1)
    }

    @Test func exhaustedRetriesThrowsLastError() async throws {
        let counter = Counter()
        await #expect(throws: TestError.self) {
            try await withRetry(attempts: 3,
                                initialBackoff: .zero) { _ in
                await counter.increment()
                throw TestError()
            }
        }
        #expect(await counter.value == 3)
    }

    @Test func errorNotWorthRetryingIsThrownAfterOneAttempt() async throws {
        let counter = Counter()
        await #expect(throws: TestError.self) {
            try await withRetry(attempts: 3,
                                initialBackoff: .zero,
                                isRetryable: { _ in false }) { _ in
                await counter.increment()
                throw TestError()
            }
        }
        #expect(await counter.value == 1)
    }
}

struct TransientFetchErrorTests {
    private func rejected(status: Int) -> any Error {
        NSError(domain: NSURLErrorDomain,
                code: NSURLErrorBadServerResponse,
                userInfo: ["statusCode": status])
    }

    @Test func networkAndServerFailuresAreWorthRetrying() {
        #expect(APIService.isTransient(URLError(.timedOut)))
        #expect(APIService.isTransient(URLError(.networkConnectionLost)))
        #expect(APIService.isTransient(rejected(status: 500)))
        #expect(APIService.isTransient(rejected(status: 503)))
        #expect(APIService.isTransient(rejected(status: 429)))
        #expect(APIService.isTransient(TestError()))
    }

    @Test func answersThatWouldRepeatAreNot() {
        #expect(!APIService.isTransient(rejected(status: 404)))
        #expect(!APIService.isTransient(rejected(status: 400)))
        #expect(!APIService.isTransient(AmtrakClientError.noTrainFound(id: "48-1")))
        #expect(!APIService.isTransient(DecodingError.dataCorrupted(.init(codingPath: [],
                                                                         debugDescription: "bad"))))
        #expect(!APIService.isTransient(URLError(.cancelled)))
        #expect(!APIService.isTransient(CancellationError()))
    }
}

private struct TestError: Error, Equatable {}
