import XCTest
@testable import EYZFlowPushCore

final class DeviceIDTests: XCTestCase {
    private var suite: String!

    override func setUp() {
        suite = "eyzflow.push.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testDefaultKeyIsThePlayersKey() {
        XCTAssertEqual(UserDefaultsPushDeviceIDStore.defaultKey, "eyzflow.deviceId")
        XCTAssertNil(UserDefaultsPushDeviceIDStore().suiteName)
    }

    func testReadsAStoredId() {
        UserDefaults(suiteName: suite)!.set("player-device", forKey: "eyzflow.deviceId")
        XCTAssertEqual(UserDefaultsPushDeviceIDStore(suiteName: suite).read(), "player-device")
    }

    func testCreatesAndKeepsAUUIDv4() {
        let store = UserDefaultsPushDeviceIDStore(suiteName: suite)
        let id = store.read()
        XCTAssertTrue(isUUIDv4(id), id)
        XCTAssertEqual(store.read(), id)
        XCTAssertEqual(UserDefaultsPushDeviceIDStore(suiteName: suite).read(), id)
        XCTAssertEqual(UserDefaults(suiteName: suite)!.string(forKey: "eyzflow.deviceId"), id)
    }

    func testReplacesAnEmptyStoredId() {
        UserDefaults(suiteName: suite)!.set("", forKey: "eyzflow.deviceId")
        XCTAssertTrue(isUUIDv4(UserDefaultsPushDeviceIDStore(suiteName: suite).read()))
    }

    func testAppsOwnId() async {
        let given = await MemoryPushDeviceIDStore("app-device").read()
        XCTAssertEqual(given, "app-device")
        let blank = await MemoryPushDeviceIDStore(" ").read()
        XCTAssertTrue(isUUIDv4(blank))
    }

    func testAppsDeviceIdIsSent() async throws {
        let mock = Mock()
        let registrar = PushRegistrar(
            api: mock.api(),
            accessToken: { "t" },
            deviceIds: MemoryPushDeviceIDStore("app-device"),
            flag: MemoryPushRegistrationFlagStore()
        )
        _ = try await registrar.state()
        XCTAssertEqual(mock.requests[0].header("x-device-id"), "app-device")
    }

    func testUUIDsDiffer() {
        XCTAssertNotEqual(newUUIDv4(), newUUIDv4())
    }

    private func isUUIDv4(_ id: String) -> Bool {
        id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression) != nil
    }
}
