import XCTest
@testable import EYZFlowPushCore

/// Direct APNs mode: the raw device token, its environment, and APNs
/// payloads read the same as Firebase ones.
final class APNsTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)

    // MARK: - Device token

    func testTokenHexIsLowerCaseAndKeepsLeadingZeros() {
        let data = Data([0x00, 0x0f, 0xa0, 0xff, 0x7B])
        XCTAssertEqual(apnsTokenHex(data), "000fa0ff7b")
        XCTAssertEqual(apnsTokenHex(Data(repeating: 0xAB, count: 32)), token)
    }

    // MARK: - Environment

    private func profile(_ apsEnvironment: String?) -> Data {
        let entitlement = apsEnvironment.map { "<key>aps-environment</key>\n<string>\($0)</string>\n" } ?? ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        <key>Name</key><string>Example</string>
        <key>Entitlements</key>
        <dict>
        \(entitlement)<key>application-identifier</key><string>TEAM.com.example</string>
        </dict>
        </dict>
        </plist>
        """
        // The signature around the plist is binary, with bytes UTF-8 refuses.
        var data = Data([0x30, 0x82, 0xff, 0xfe, 0x00, 0xc3, 0x28])
        data.append(Data(plist.utf8))
        data.append(Data([0xa0, 0x82, 0x00, 0xff]))
        return data
    }

    func testProfileDevelopmentIsSandbox() {
        XCTAssertEqual(ApnsEnvironment.fromProvisioningProfile(profile("development")), .sandbox)
    }

    func testProfileProductionIsProduction() {
        XCTAssertEqual(ApnsEnvironment.fromProvisioningProfile(profile("production")), .production)
    }

    func testProfileWithoutPushOrUnreadableGivesNothing() {
        XCTAssertNil(ApnsEnvironment.fromProvisioningProfile(profile(nil)))
        XCTAssertNil(ApnsEnvironment.fromProvisioningProfile(Data([0x00, 0x01, 0xff])))
        XCTAssertNil(ApnsEnvironment.fromProvisioningProfile(profile("staging")))
    }

    func testProfileWinsOverTheBuildConfiguration() {
        // A release build signed for development still gets sandbox tokens.
        XCTAssertEqual(
            ApnsEnvironment.resolve(provisioningProfile: profile("development"), isSimulator: false, isDebugBuild: false),
            .sandbox
        )
        // An Ad Hoc build of a debug configuration gets production tokens.
        XCTAssertEqual(
            ApnsEnvironment.resolve(provisioningProfile: profile("production"), isSimulator: false, isDebugBuild: true),
            .production
        )
    }

    func testWithoutProfileSimulatorAndDebugAreSandboxElseProduction() {
        XCTAssertEqual(ApnsEnvironment.resolve(provisioningProfile: nil, isSimulator: true, isDebugBuild: false), .sandbox)
        XCTAssertEqual(ApnsEnvironment.resolve(provisioningProfile: nil, isSimulator: false, isDebugBuild: true), .sandbox)
        XCTAssertEqual(ApnsEnvironment.resolve(provisioningProfile: nil, isSimulator: false, isDebugBuild: false), .production)
        XCTAssertEqual(
            ApnsEnvironment.resolve(provisioningProfile: profile(nil), isSimulator: false, isDebugBuild: false),
            .production
        )
    }

    // MARK: - Registration body

    func testApnsRegistrationBody() throws {
        let body = PushTokenRegistration.apns(token: token, environment: .sandbox, locale: "de", marketingOptIn: true).jsonObject
        XCTAssertEqual(body["provider"] as? String, "apns")
        XCTAssertEqual(body["token"] as? String, token)
        XCTAssertEqual(body["apns_environment"] as? String, "sandbox")
        XCTAssertEqual(body["platform"] as? String, "ios")
        XCTAssertEqual(body["locale"] as? String, "de")
        XCTAssertEqual(body["marketing_opt_in"] as? Bool, true)
        XCTAssertNil(body["subscription"])

        let noEnvironment = PushTokenRegistration.apns(token: token, environment: nil).jsonObject
        XCTAssertNil(noEnvironment["apns_environment"])
    }

    func testFcmBodyNeverCarriesAnEnvironment() {
        var registration = PushTokenRegistration.fcm(token: "fcm-1")
        registration.apnsEnvironment = .sandbox
        XCTAssertNil(registration.jsonObject["apns_environment"])
    }

    func testRegistrarInApnsModeSendsTheApnsToken() async throws {
        let mock = Mock()
        let flag = MemoryPushRegistrationFlagStore()
        let registrar = PushRegistrar(
            api: mock.api(),
            accessToken: TokenBox("viewer-token").provider,
            deviceIds: MemoryPushDeviceIDStore("device-1"),
            flag: flag,
            locale: "de",
            tokenKind: .apns(environment: .production)
        )
        XCTAssertEqual(registrar.tokenKind, .apns(environment: .production))
        try await registrar.register(token: token, marketingOptIn: nil)

        let sent = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(sent.call, "PUT /v1/content/storefront/sf-1/push-token")
        XCTAssertEqual(sent.header("Authorization"), "Bearer viewer-token")
        XCTAssertEqual(sent.header("x-device-id"), "device-1")
        XCTAssertEqual(
            String(decoding: sent.body ?? Data(), as: UTF8.self),
            #"{"apns_environment":"production","locale":"de","platform":"ios","provider":"apns","token":"\#(token)"}"#
        )

        // A changed device token is registered again, as an APNs token
        // (after asking the API, as there is no viewer key).
        let changed = String(repeating: "cd", count: 32)
        let state = try await registrar.tokenDidChange(changed)
        XCTAssertNotNil(state)
        XCTAssertEqual(mock.calls, [
            "PUT /v1/content/storefront/sf-1/push-token",
            "GET /v1/content/storefront/sf-1/push-token",
            "PUT /v1/content/storefront/sf-1/push-token",
        ])
        XCTAssertEqual(mock.requests.last?.json?["provider"] as? String, "apns")
        XCTAssertEqual(mock.requests.last?.json?["token"] as? String, changed)
        XCTAssertNil(mock.requests.last?.json?["marketing_opt_in"])
    }

    func testRegistrarDefaultsToFcm() {
        let registrar = PushRegistrar(api: Mock().api(), accessToken: TokenBox("t").provider, flag: MemoryPushRegistrationFlagStore())
        XCTAssertEqual(registrar.tokenKind, .fcm)
    }

    // MARK: - Push config

    func testPushConfigReadsApnsEnabled() throws {
        let on = try JSONDecoder().decode(
            PushConfig.self,
            from: Data(#"{"web_push_public_key":null,"fcm_enabled":false,"apns_enabled":true}"#.utf8)
        )
        XCTAssertEqual(on, PushConfig(webPushPublicKey: nil, fcmEnabled: false, apnsEnabled: true))
        // An API from before direct APNs.
        let before = try JSONDecoder().decode(PushConfig.self, from: Data(#"{"fcm_enabled":true}"#.utf8))
        XCTAssertFalse(before.apnsEnabled)
        XCTAssertEqual(before, PushConfig(webPushPublicKey: nil, fcmEnabled: true))
    }

    // MARK: - Payloads straight from Apple

    /// The payload as the API sends it to Apple: `aps`, then the data keys
    /// at the top level, then `image`.
    private func apnsUserInfo(_ json: String) throws -> [AnyHashable: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func testCampaignPayloadReadsAsACampaign() throws {
        let userInfo = try apnsUserInfo(
            #"{"aps":{"alert":{"title":"New","body":"Watch now"},"mutable-content":1},"#
                + #""campaign_id":"c-1","link":"https://shop.test/film","image":"https://img.test/a.jpg"}"#
        )
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: userInfo))
        XCTAssertEqual(message.campaignId, "c-1")
        XCTAssertNil(message.journeyId)
        XCTAssertEqual(message.linkURL?.absoluteString, "https://shop.test/film")
        XCTAssertEqual(message.imageURL?.absoluteString, "https://img.test/a.jpg")
        XCTAssertEqual(EYZFlowPushMessage.imageURL(in: userInfo)?.absoluteString, "https://img.test/a.jpg")
        XCTAssertNil(message.data["aps"])
        XCTAssertEqual(message.openRef, .campaign("c-1"))
    }

    func testJourneyPayloadReadsAsAJourney() throws {
        let userInfo = try apnsUserInfo(
            #"{"aps":{"alert":{"title":"Hi","body":"Back again"}},"journey_id":"j-1","journey_step_id":"s-2","link":""}"#
        )
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: userInfo))
        XCTAssertEqual(message.campaignId, "")
        XCTAssertEqual(message.journeyId, "j-1")
        XCTAssertEqual(message.journeyStepId, "s-2")
        XCTAssertNil(message.linkURL)
        XCTAssertNil(message.imageURL)
        XCTAssertEqual(message.openRef, .journey("j-1", stepId: "s-2"))
    }

    func testOtherApnsPushIsNotEYZFlow() throws {
        let userInfo = try apnsUserInfo(#"{"aps":{"alert":"Your own"},"order":"42"}"#)
        XCTAssertNil(EYZFlowPushMessage(userInfo: userInfo))
    }

    func testOpensFromApnsPayloadsAreReported() async throws {
        let mock = Mock { _ in Reply(204) }
        let reporter = PushOpenReporter(
            api: mock.api(),
            accessToken: TokenBox("viewer-token").provider,
            deviceIds: MemoryPushDeviceIDStore("device-1"),
            store: MemoryPendingPushOpenStore()
        )
        let campaign = try XCTUnwrap(EYZFlowPushMessage(userInfo: apnsUserInfo(
            #"{"aps":{"alert":{"title":"T","body":"B"}},"campaign_id":"c-1","link":""}"#
        )))
        let journey = try XCTUnwrap(EYZFlowPushMessage(userInfo: apnsUserInfo(
            #"{"aps":{"alert":{"title":"T","body":"B"}},"journey_id":"j-1","journey_step_id":"s-2","link":""}"#
        )))
        await reporter.opened(campaign)
        await reporter.opened(journey)

        XCTAssertEqual(mock.calls, [
            "POST /v1/content/storefront/sf-1/push-opens",
            "POST /v1/content/storefront/sf-1/push-opens",
        ])
        XCTAssertEqual(String(decoding: mock.requests[0].body ?? Data(), as: UTF8.self), #"{"campaign_id":"c-1"}"#)
        XCTAssertEqual(
            String(decoding: mock.requests[1].body ?? Data(), as: UTF8.self),
            #"{"journey_id":"j-1","journey_step_id":"s-2"}"#
        )
    }

    // MARK: - Waiting for the device token

    func testWaiterReturnsATokenAlreadyGiven() async throws {
        let waiter = ApnsTokenWaiter()
        await waiter.received(token)
        let got = try await waiter.next(timeout: 0.01)
        XCTAssertEqual(got, token)
    }

    func testWaiterWaitsForTheToken() async throws {
        let waiter = ApnsTokenWaiter()
        async let first = waiter.next(timeout: 5)
        async let second = waiter.next(timeout: 5)
        try await Task.sleep(nanoseconds: 50_000_000)
        await waiter.received(token)
        let got = try await [first, second]
        XCTAssertEqual(got, [token, token])
    }

    func testWaiterFailsWhenRegisteringFails() async {
        let waiter = ApnsTokenWaiter()
        async let wait = waiter.next(timeout: 5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await waiter.failed("no valid aps-environment entitlement")
        do {
            _ = try await wait
            XCTFail("expected apnsTokenUnavailable")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .apnsTokenUnavailable("no valid aps-environment entitlement"))
        }
        // A token that comes later still reaches the next waiter.
        await waiter.received(token)
        let got = try? await waiter.next(timeout: 0.01)
        XCTAssertEqual(got, token)
    }

    func testWaiterTimesOutAndSaysToForwardTheToken() async {
        let waiter = ApnsTokenWaiter()
        do {
            _ = try await waiter.next(timeout: 0.05)
            XCTFail("expected apnsTokenUnavailable")
        } catch let EYZFlowPushError.apnsTokenUnavailable(reason) {
            XCTAssertTrue(reason.contains("setAPNSToken"))
        } catch {
            XCTFail("unexpected \(error)")
        }
        // A late token resumes nothing twice and is kept.
        await waiter.received(token)
        let kept = await waiter.token
        XCTAssertEqual(kept, token)
    }

    func testErrorNeverShowsATokenAndHasNoApiCode() {
        let error = EYZFlowPushError.apnsTokenUnavailable("timed out")
        XCTAssertEqual(error.description, "No APNs device token: timed out")
        XCTAssertNil(error.code)
    }
}
