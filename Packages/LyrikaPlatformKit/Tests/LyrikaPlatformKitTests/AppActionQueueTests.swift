import LyrikaPlatformKit
import XCTest

final class AppActionQueueTests: XCTestCase {
    private struct SourceUnavailable: Error {}

    @MainActor
    func testSecondActionWaitsForFirstAndStillRunsAfterFailure() async throws {
        let actions = AppActionQueue()
        let (completion, release) = AsyncStream<Void>.makeStream()
        var history: [String] = []
        let first: Task<Void, Error> = actions.enqueue {
            history.append("refresh started")
            for await _ in completion {}
            history.append("refresh failed")
            throw SourceUnavailable()
        }
        let second = actions.enqueue {
            history.append("next track")
            return true
        }

        await Task.yield()
        release.finish()
        do {
            try await first.value
            XCTFail("Expected the refresh failure to reach its caller")
        } catch is SourceUnavailable {}
        let succeeded = try await second.value
        XCTAssertTrue(succeeded)
        XCTAssertEqual(history, ["refresh started", "refresh failed", "next track"])
    }
}
