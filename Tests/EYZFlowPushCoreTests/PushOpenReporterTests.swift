import XCTest
@testable import EYZFlowPushCore

/// A clock the test moves.
final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { _now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { _now += seconds } }
    var provider: @Sendable () -> Date { { [self] in now } }
}

final class PushOpenReporterTests: XCTestCase {
    private let path = "/v1/content/storefront/sf-1/push-opens"

    private func reporter(
        _ mock: Mock,
        token: TokenBox = TokenBox("viewer-token"),
        store: MemoryPendingPushOpenStore = MemoryPendingPushOpenStore(),
        clock: Clock = Clock()
    ) -> PushOpenReporter {
        PushOpenReporter(
            api: mock.api(),
            accessToken: token.provider,
            deviceIds: MemoryPushDeviceIDStore("device-1"),
            store: store,
            now: clock.provider
        )
    }

    private func message(_ userInfo: [AnyHashable: Any]) -> EYZFlowPushMessage {
        EYZFlowPushMessage(userInfo: userInfo)!
    }

    func testCampaignOpenIsSentOnce() async throws {
        let mock = Mock { _ in Reply(204) }
        let reporter = reporter(mock)
        await reporter.opened(message(["campaign_id": "c-1", "link": "https://a.test"]))

        XCTAssertEqual(mock.calls, ["POST \(path)"])
        let sent = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(sent.header("Authorization"), "Bearer viewer-token")
        XCTAssertEqual(sent.header("x-device-id"), "device-1")
        XCTAssertEqual(sent.header("Content-Type"), "application/json")
        XCTAssertEqual(String(decoding: sent.body ?? Data(), as: UTF8.self), #"{"campaign_id":"c-1"}"#)
        let pending = await reporter.pending()
        XCTAssertEqual(pending, [])

        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testJourneyOpenBody() async throws {
        let mock = Mock { _ in Reply(204) }
        await reporter(mock).opened(message(["journey_id": "j-1", "journey_step_id": "s-2"]))
        let sent = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(
            String(decoding: sent.body ?? Data(), as: UTF8.self),
            #"{"journey_id":"j-1","journey_step_id":"s-2"}"#
        )
    }

    func testNoCallWithoutAWholeReference() async {
        let mock = Mock { _ in Reply(204) }
        let reporter = reporter(mock)
        await reporter.opened(message(["journey_id": "j-1"]))
        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 0)
        let pending = await reporter.pending()
        XCTAssertEqual(pending, [])
    }

    func testSignedOutOpenWaitsForSignIn() async throws {
        let mock = Mock { _ in Reply(204) }
        let token = TokenBox(nil)
        let store = MemoryPendingPushOpenStore()
        let clock = Clock()
        let reporter = reporter(mock, token: token, store: store, clock: clock)

        await reporter.opened(message(["campaign_id": "c-1"]))
        XCTAssertEqual(mock.requests.count, 0)
        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 0)
        let waiting = await store.load()
        XCTAssertEqual(waiting.map(\.ref), [.campaign("c-1")])
        XCTAssertEqual(waiting.first?.failures, 0)

        clock.advance(23 * 60 * 60)
        token.token = "viewer-token"
        await reporter.flush()
        XCTAssertEqual(mock.calls, ["POST \(path)"])
        XCTAssertEqual(mock.requests.first?.header("Authorization"), "Bearer viewer-token")
        let after = await store.load()
        XCTAssertEqual(after, [])

        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testSignedOutOpenIsDroppedAfter24Hours() async {
        let mock = Mock { _ in Reply(204) }
        let token = TokenBox(nil)
        let store = MemoryPendingPushOpenStore()
        let clock = Clock()
        let reporter = reporter(mock, token: token, store: store, clock: clock)

        await reporter.opened(message(["journey_id": "j-1", "journey_step_id": "s-1"]))
        clock.advance(24 * 60 * 60 + 1)
        token.token = "viewer-token"
        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 0)
        let after = await store.load()
        XCTAssertEqual(after, [])
    }

    func testFailedOpenIsRetriedOnceThenDropped() async {
        let mock = Mock { _ in Reply(500, #"{"code":"oops"}"#) }
        let store = MemoryPendingPushOpenStore()
        let reporter = reporter(mock, store: store)

        await reporter.opened(message(["campaign_id": "c-1"]))
        XCTAssertEqual(mock.requests.count, 1)
        let once = await store.load()
        XCTAssertEqual(once.first?.failures, 1)

        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 2)
        let after = await store.load()
        XCTAssertEqual(after, [])

        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 2)
    }

    func testRetrySucceeds() async {
        let failFirst = TokenBox(nil) // used as a flag: nil until the first call
        let mock = Mock { _ in
            if failFirst.token == nil {
                failFirst.token = "failed"
                return Reply(503)
            }
            return Reply(204)
        }
        let store = MemoryPendingPushOpenStore()
        let reporter = reporter(mock, store: store)
        await reporter.opened(message(["campaign_id": "c-1"]))
        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 2)
        let after = await store.load()
        XCTAssertEqual(after, [])
    }

    func testUnauthorizedNeverThrowsAndCountsAsAFailure() async {
        let mock = Mock { _ in Reply(401) }
        let store = MemoryPendingPushOpenStore()
        let reporter = reporter(mock, store: store)
        await reporter.opened(message(["campaign_id": "c-1"]))
        await reporter.flush()
        await reporter.flush()
        XCTAssertEqual(mock.requests.count, 2)
        let after = await store.load()
        XCTAssertEqual(after, [])
    }

    func testOpensWaitAcrossLaunches() async {
        let suite = "eyzflow.push.tests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let mock = Mock { _ in Reply(204) }
        let token = TokenBox(nil)

        let first = PushOpenReporter(
            api: mock.api(), accessToken: token.provider, deviceIds: MemoryPushDeviceIDStore("device-1"),
            store: UserDefaultsPendingPushOpenStore(storefrontId: "sf-1", suiteName: suite)
        )
        await first.opened(message(["journey_id": "j-1", "journey_step_id": "s-1"]))
        XCTAssertEqual(mock.requests.count, 0)

        token.token = "viewer-token"
        let second = PushOpenReporter(
            api: mock.api(), accessToken: token.provider, deviceIds: MemoryPushDeviceIDStore("device-1"),
            store: UserDefaultsPendingPushOpenStore(storefrontId: "sf-1", suiteName: suite)
        )
        await second.flush()
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(
            String(decoding: mock.requests.first?.body ?? Data(), as: UTF8.self),
            #"{"journey_id":"j-1","journey_step_id":"s-1"}"#
        )
        let after = await second.pending()
        XCTAssertEqual(after, [])
    }

    func testConcurrentFlushesSendOnce() async {
        let mock = Mock { _ in Reply(204) }
        let token = TokenBox(nil)
        let reporter = reporter(mock, token: token)
        await reporter.opened(message(["campaign_id": "c-1"]))
        await reporter.opened(message(["journey_id": "j-1", "journey_step_id": "s-1"]))
        token.token = "viewer-token"

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await reporter.flush() }
            }
        }
        XCTAssertEqual(mock.requests.count, 2)
        let pending = await reporter.pending()
        XCTAssertEqual(pending, [])
    }

    func testSameNotificationTappedTwiceWaitsOnce() async {
        let mock = Mock { _ in Reply(204) }
        let reporter = reporter(mock, token: TokenBox(nil))
        await reporter.opened(message(["campaign_id": "c-1"]))
        await reporter.opened(message(["campaign_id": "c-1"]))
        let pending = await reporter.pending()
        XCTAssertEqual(pending.count, 1)
    }
}
