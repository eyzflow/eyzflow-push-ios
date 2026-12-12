import XCTest
@testable import EYZFlowPushCore

final class PushRegistrarTests: XCTestCase {
    private func registrar(
        _ mock: Mock,
        token: TokenBox = TokenBox("viewer-token"),
        flag: MemoryPushRegistrationFlagStore = MemoryPushRegistrationFlagStore(),
        viewer: TokenBox? = nil
    ) -> PushRegistrar {
        PushRegistrar(
            api: mock.api(),
            accessToken: token.provider,
            deviceIds: MemoryPushDeviceIDStore("device-1"),
            flag: flag,
            locale: "de",
            viewerKey: viewer?.provider
        )
    }

    func testNoAccessTokenSendsNothing() async {
        let mock = Mock()
        let registrar = registrar(mock, token: TokenBox(nil))
        for call in [
            { try await registrar.register(token: "fcm-1", marketingOptIn: true) as Any },
            { try await registrar.setConsent(true) as Any },
            { try await registrar.state() as Any },
            { try await registrar.unregister() as Any },
        ] {
            do {
                _ = try await call()
                XCTFail("expected notSignedIn")
            } catch {
                XCTAssertEqual(error as? EYZFlowPushError, .notSignedIn)
            }
        }
        XCTAssertEqual(mock.requests.count, 0)
    }

    func testEmptyAccessTokenSendsNothing() async {
        let mock = Mock()
        do {
            try await registrar(mock, token: TokenBox("  ")).register(token: "fcm-1")
            XCTFail("expected notSignedIn")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .notSignedIn)
        }
        XCTAssertEqual(mock.requests.count, 0)
    }

    func testRegisterSendsTokenDeviceLocaleAndPlatform() async throws {
        let mock = Mock()
        let flag = MemoryPushRegistrationFlagStore()
        let registrar = registrar(mock, flag: flag)
        let state = try await registrar.register(token: "fcm-1", marketingOptIn: nil)
        XCTAssertTrue(state.registered)
        let sent = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(sent.header("Authorization"), "Bearer viewer-token")
        XCTAssertEqual(sent.header("x-device-id"), "device-1")
        XCTAssertEqual(
            String(data: sent.body ?? Data(), encoding: .utf8),
            #"{"locale":"de","platform":"ios","provider":"fcm","token":"fcm-1"}"#
        )
        let registered = await flag.isRegistered()
        XCTAssertTrue(registered)
    }

    func testTokenRotationRegistersAgainWithConsentLeftOut() async throws {
        let mock = Mock()
        let registrar = registrar(mock)
        try await registrar.register(token: "fcm-1", marketingOptIn: true)

        let same = try await registrar.tokenDidChange("fcm-1")
        XCTAssertNil(same)
        XCTAssertEqual(mock.requests.count, 1)

        let rotated = try await registrar.tokenDidChange("fcm-2")
        XCTAssertNotNil(rotated)
        XCTAssertEqual(mock.calls, [
            "PUT /v1/content/storefront/sf-1/push-token",
            "GET /v1/content/storefront/sf-1/push-token",
            "PUT /v1/content/storefront/sf-1/push-token",
        ])
        let body = try XCTUnwrap(mock.requests[2].json)
        XCTAssertEqual(body["token"] as? String, "fcm-2")
        XCTAssertNil(body["marketing_opt_in"])
        XCTAssertEqual(mock.requests[2].header("x-device-id"), "device-1")
        let current = await registrar.registeredToken
        XCTAssertEqual(current, "fcm-2")
    }

    func testTokenAtLaunchRegistersAgainWhenRegisteredBefore() async throws {
        let mock = Mock()
        // A new process: registered on an earlier run, nothing sent yet.
        let registrar = registrar(mock, flag: MemoryPushRegistrationFlagStore(true))
        let state = try await registrar.tokenDidChange("fcm-1")
        XCTAssertNotNil(state)
        // First it checks that this viewer has a token on this device.
        XCTAssertEqual(mock.calls, [
            "GET /v1/content/storefront/sf-1/push-token",
            "PUT /v1/content/storefront/sf-1/push-token",
        ])
        XCTAssertNil(mock.requests[1].json?["marketing_opt_in"])

        // Without a viewer key every automatic re-register checks first, as
        // the viewer may have changed in this process.
        try await registrar.tokenDidChange("fcm-2")
        XCTAssertEqual(mock.calls.suffix(2), [
            "GET /v1/content/storefront/sf-1/push-token",
            "PUT /v1/content/storefront/sf-1/push-token",
        ])
    }

    func testTokenAtLaunchForAnotherViewerSendsNoToken() async throws {
        // Viewer A enabled push and signed out without `disable`; viewer B,
        // who never enabled it, is signed in at the next launch.
        let mock = Mock { sent in
            sent.method == "GET"
                ? Reply(200, #"{"registered":false,"marketing_opt_in":false}"#)
                : Reply(200, #"{"registered":true,"marketing_opt_in":false}"#)
        }
        let flag = MemoryPushRegistrationFlagStore(true)
        let registrar = registrar(mock, token: TokenBox("viewer-b"), flag: flag)
        do {
            _ = try await registrar.tokenDidChange("fcm-1")
            XCTFail("expected noPushToken")
        } catch {
            // Reported, so the app can ask the viewer to turn notifications on.
            XCTAssertEqual(error as? EYZFlowPushError, .noPushToken)
        }
        XCTAssertEqual(mock.calls, ["GET /v1/content/storefront/sf-1/push-token"])
        let registered = await flag.isRegistered()
        XCTAssertFalse(registered)

        // The next token sends nothing either.
        try await registrar.tokenDidChange("fcm-2")
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testViewerKeyRegistersAgainOnlyForTheSameViewer() async throws {
        let mock = Mock()
        let flag = MemoryPushRegistrationFlagStore()
        let viewer = TokenBox("viewer-a")
        let token = TokenBox("token-a")
        let registrar = registrar(mock, token: token, flag: flag, viewer: viewer)
        try await registrar.register(token: "fcm-1", marketingOptIn: true)
        let storedKey = await flag.viewerKey()
        XCTAssertEqual(storedKey, "viewer-a")

        // Viewer B signs in without A signing out properly: nothing is sent.
        viewer.token = "viewer-b"
        token.token = "token-b"
        let forB = try await registrar.tokenDidChange("fcm-2")
        XCTAssertNil(forB)
        XCTAssertEqual(mock.requests.count, 1)

        // A is back: the rotated token is sent, with no check first.
        viewer.token = "viewer-a"
        token.token = "token-a"
        let forA = try await registrar.tokenDidChange("fcm-3")
        XCTAssertNotNil(forA)
        XCTAssertEqual(mock.calls, [
            "PUT /v1/content/storefront/sf-1/push-token",
            "PUT /v1/content/storefront/sf-1/push-token",
        ])
        XCTAssertEqual(mock.requests[1].header("Authorization"), "Bearer token-a")
        XCTAssertNil(mock.requests[1].json?["marketing_opt_in"])
    }

    func testViewerKeyAtLaunchRegistersTheSameViewerAgain() async throws {
        let mock = Mock()
        let flag = MemoryPushRegistrationFlagStore(true, viewerKey: "viewer-a")
        let registrar = registrar(mock, flag: flag, viewer: TokenBox("viewer-a"))
        let state = try await registrar.tokenDidChange("fcm-1")
        XCTAssertNotNil(state)
        XCTAssertEqual(mock.calls, ["PUT /v1/content/storefront/sf-1/push-token"])
    }

    func testAnotherViewersStateKeepsTheRegistration() async throws {
        let mock = Mock { _ in Reply(200, #"{"registered":false,"marketing_opt_in":false}"#) }
        let flag = MemoryPushRegistrationFlagStore(true, viewerKey: "viewer-a")
        _ = try await registrar(mock, flag: flag, viewer: TokenBox("viewer-b")).state()
        let registered = await flag.isRegistered()
        XCTAssertTrue(registered)
        let key = await flag.viewerKey()
        XCTAssertEqual(key, "viewer-a")
    }

    func testSignedOutStopsRegisteringWithoutARequest() async throws {
        let mock = Mock()
        let flag = MemoryPushRegistrationFlagStore()
        let token = TokenBox("viewer-a")
        let registrar = registrar(mock, token: token, flag: flag)
        try await registrar.register(token: "fcm-1", marketingOptIn: true)
        token.token = nil
        await registrar.signedOut()
        XCTAssertEqual(mock.requests.count, 1)
        let registered = await flag.isRegistered()
        XCTAssertFalse(registered)

        token.token = "viewer-b"
        let state = try await registrar.tokenDidChange("fcm-2")
        XCTAssertNil(state)
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testTokenRotationBeforeEnableSendsNothing() async throws {
        let mock = Mock()
        let state = try await registrar(mock).tokenDidChange("fcm-1")
        XCTAssertNil(state)
        XCTAssertEqual(mock.requests.count, 0)
    }

    func testTokenRotationWhileSignedOutSendsNothing() async throws {
        let mock = Mock()
        let token = TokenBox("viewer-token")
        let registrar = registrar(mock, token: token)
        try await registrar.register(token: "fcm-1")
        token.token = nil
        let state = try await registrar.tokenDidChange("fcm-2")
        XCTAssertNil(state)
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testRotationAfterDisableSendsNothing() async throws {
        let mock = Mock()
        let registrar = registrar(mock)
        try await registrar.register(token: "fcm-1")
        mock.handler = { _ in Reply(204) }
        try await registrar.unregister()
        let state = try await registrar.tokenDidChange("fcm-2")
        XCTAssertNil(state)
        XCTAssertEqual(mock.calls, [
            "PUT /v1/content/storefront/sf-1/push-token",
            "DELETE /v1/content/storefront/sf-1/push-token",
        ])
    }

    func test401IsReportedOnceAndNotRetried() async throws {
        let mock = Mock { _ in Reply(401) }
        let token = TokenBox("expired")
        let registrar = registrar(mock, token: token, flag: MemoryPushRegistrationFlagStore(true))
        do {
            _ = try await registrar.tokenDidChange("fcm-1")
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .unauthorized)
        }
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(token.reads, 1)
    }

    func testAccessTokenIsReadForEveryRequest() async throws {
        let mock = Mock()
        let token = TokenBox("first")
        let registrar = registrar(mock, token: token)
        try await registrar.register(token: "fcm-1")
        token.token = "second"
        try await registrar.setConsent(true)
        XCTAssertEqual(mock.requests.map { $0.header("Authorization") }, ["Bearer first", "Bearer second"])
    }

    func testConsentNeedsARegisteredToken() async {
        let mock = Mock { _ in Reply(404, #"{"code":"no_push_token","message":"Register one first."}"#) }
        do {
            try await registrar(mock).setConsent(true)
            XCTFail("expected noPushToken")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .noPushToken)
        }
    }

    func testStateUpdatesTheFlag() async throws {
        let mock = Mock { _ in Reply(200, #"{"registered":false,"marketing_opt_in":false}"#) }
        let flag = MemoryPushRegistrationFlagStore(true)
        _ = try await registrar(mock, flag: flag).state()
        let registered = await flag.isRegistered()
        XCTAssertFalse(registered)
    }

    func testUnregisterClearsTheFlagEvenWhenTheRequestFails() async {
        let mock = Mock { _ in Reply(500) }
        let flag = MemoryPushRegistrationFlagStore(true)
        do {
            try await registrar(mock, flag: flag).unregister()
            XCTFail("expected an error")
        } catch {}
        let registered = await flag.isRegistered()
        XCTAssertFalse(registered)
    }

    func testDefaultLocale() {
        XCTAssertEqual(defaultPushLocale(["de-AT", "en"]), "de")
        XCTAssertEqual(defaultPushLocale(["fr_BE"]), "fr")
        XCTAssertEqual(defaultPushLocale(["EN"]), "en")
        XCTAssertNil(defaultPushLocale([]))
    }
}
