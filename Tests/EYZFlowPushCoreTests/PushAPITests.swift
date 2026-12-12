import XCTest
@testable import EYZFlowPushCore

final class PushAPITests: XCTestCase {
    func testPushConfigHasNoAuthAndReadsTheBody() async throws {
        let mock = Mock { _ in Reply(200, #"{"web_push_public_key":"BKey","fcm_enabled":true}"#) }
        let config = try await mock.api().pushConfig()
        XCTAssertEqual(config, PushConfig(webPushPublicKey: "BKey", fcmEnabled: true))
        XCTAssertEqual(mock.calls, ["GET /v1/content/storefront/sf-1/push-config"])
        XCTAssertNil(mock.requests[0].header("Authorization"))
        XCTAssertNil(mock.requests[0].header("x-device-id"))
    }

    func testPushConfigWithNullKey() async throws {
        let mock = Mock { _ in Reply(200, #"{"web_push_public_key":null,"fcm_enabled":false}"#) }
        let config = try await mock.api().pushConfig()
        XCTAssertNil(config.webPushPublicKey)
        XCTAssertFalse(config.fcmEnabled)
    }

    func testRegisterSendsHeadersAndFCMBody() async throws {
        let mock = Mock { _ in Reply(200, #"{"registered":true,"marketing_opt_in":true}"#) }
        let state = try await mock.api().register(
            .fcm(token: "fcm-1", locale: "de", platform: "ios", marketingOptIn: true),
            accessToken: "viewer-token",
            deviceId: "device-1"
        )
        XCTAssertEqual(state, ViewerPushState(registered: true, marketingOptIn: true))
        let sent = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(sent.call, "PUT /v1/content/storefront/sf-1/push-token")
        XCTAssertEqual(sent.header("Authorization"), "Bearer viewer-token")
        XCTAssertEqual(sent.header("x-device-id"), "device-1")
        XCTAssertEqual(sent.header("Content-Type"), "application/json")
        let body = try XCTUnwrap(sent.json)
        XCTAssertEqual(body["provider"] as? String, "fcm")
        XCTAssertEqual(body["token"] as? String, "fcm-1")
        XCTAssertEqual(body["locale"] as? String, "de")
        XCTAssertEqual(body["platform"] as? String, "ios")
        XCTAssertEqual(body["marketing_opt_in"] as? Bool, true)
        XCTAssertEqual(Set(body.keys), ["provider", "token", "locale", "platform", "marketing_opt_in"])
    }

    func testRegisterLeavesOutAnOmittedOptIn() async throws {
        let mock = Mock()
        _ = try await mock.api().register(.fcm(token: "fcm-1"), accessToken: "t", deviceId: "d")
        let raw = try XCTUnwrap(mock.requests.first?.body.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertFalse(raw.contains("marketing_opt_in"), raw)
        XCTAssertFalse(raw.contains("null"), raw)
        XCTAssertEqual(raw, #"{"platform":"ios","provider":"fcm","token":"fcm-1"}"#)
    }

    func testRegisterSendsFalseOptIn() async throws {
        let mock = Mock()
        _ = try await mock.api().register(.fcm(token: "fcm-1", marketingOptIn: false), accessToken: "t", deviceId: "d")
        XCTAssertEqual(mock.requests.first?.json?["marketing_opt_in"] as? Bool, false)
    }

    func testRegisterWebPushBody() async throws {
        let mock = Mock()
        _ = try await mock.api().register(
            .webPush(.init(endpoint: "https://fcm.googleapis.com/fcm/send/x", p256dh: "pk", auth: "au"), locale: "en"),
            accessToken: "t", deviceId: "d"
        )
        let body = try XCTUnwrap(mock.requests.first?.json)
        XCTAssertEqual(body["provider"] as? String, "web_push")
        XCTAssertEqual(body["platform"] as? String, "web")
        XCTAssertNil(body["token"])
        let subscription = try XCTUnwrap(body["subscription"] as? [String: Any])
        XCTAssertEqual(subscription["endpoint"] as? String, "https://fcm.googleapis.com/fcm/send/x")
        XCTAssertEqual(subscription["keys"] as? [String: String], ["p256dh": "pk", "auth": "au"])
    }

    func testConsentEndpointAndBody() async throws {
        let mock = Mock { _ in Reply(200, #"{"registered":true,"marketing_opt_in":true}"#) }
        let state = try await mock.api().setConsent(true, accessToken: "t", deviceId: "d")
        XCTAssertTrue(state.marketingOptIn)
        XCTAssertEqual(mock.calls, ["PUT /v1/content/storefront/sf-1/push-token/consent"])
        XCTAssertEqual(mock.requests[0].header("Authorization"), "Bearer t")
        XCTAssertEqual(mock.requests[0].header("x-device-id"), "d")
        let raw = mock.requests[0].body.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(raw, #"{"marketing_opt_in":true}"#)
    }

    func testConsentWithoutTokenIsNoPushToken() async {
        let mock = Mock { _ in
            Reply(404, #"{"code":"no_push_token","message":"This device has no push token. Register one first."}"#)
        }
        do {
            _ = try await mock.api().setConsent(false, accessToken: "t", deviceId: "d")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .noPushToken)
            XCTAssertEqual((error as? EYZFlowPushError)?.code, "no_push_token")
        }
    }

    func testStateEndpoint() async throws {
        let mock = Mock { _ in Reply(200, #"{"registered":false,"marketing_opt_in":false}"#) }
        let state = try await mock.api().state(accessToken: "t", deviceId: "d")
        XCTAssertEqual(state, ViewerPushState(registered: false, marketingOptIn: false))
        XCTAssertEqual(mock.calls, ["GET /v1/content/storefront/sf-1/push-token"])
        XCTAssertEqual(mock.requests[0].header("Authorization"), "Bearer t")
        XCTAssertEqual(mock.requests[0].header("x-device-id"), "d")
        XCTAssertNil(mock.requests[0].body)
    }

    func testDeleteAccepts204() async throws {
        let mock = Mock { _ in Reply(204) }
        try await mock.api().unregister(accessToken: "t", deviceId: "d")
        XCTAssertEqual(mock.calls, ["DELETE /v1/content/storefront/sf-1/push-token"])
        XCTAssertEqual(mock.requests[0].header("Authorization"), "Bearer t")
        XCTAssertEqual(mock.requests[0].header("x-device-id"), "d")
    }

    func test401IsUnauthorized() async {
        let mock = Mock { _ in Reply(401, #"{"statusCode":401,"message":"Unauthorized"}"#) }
        do {
            _ = try await mock.api().state(accessToken: "expired", deviceId: "d")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .unauthorized)
        }
        XCTAssertEqual(mock.requests.count, 1)
    }

    func test400CodesAreParsed() async {
        for code in ["push_not_configured", "invalid_endpoint", "unknown_push_service", "invalid_subscription_keys", "token_required"] {
            let mock = Mock { _ in Reply(400, #"{"code":"\#(code)","message":"Refused."}"#) }
            do {
                _ = try await mock.api().register(.fcm(token: "x"), accessToken: "t", deviceId: "d")
                XCTFail("expected an error for \(code)")
            } catch {
                XCTAssertEqual(error as? EYZFlowPushError, .server(status: 400, code: code, message: "Refused."))
                XCTAssertEqual((error as? EYZFlowPushError)?.code, code)
            }
        }
    }

    func testValidationErrorWithMessageListAndNoCode() async {
        let mock = Mock { _ in
            Reply(400, #"{"statusCode":400,"message":["provider must be one of","token must be a string"],"error":"Bad Request"}"#)
        }
        do {
            _ = try await mock.api().register(.fcm(token: "x"), accessToken: "t", deviceId: "d")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(
                error as? EYZFlowPushError,
                .server(status: 400, code: nil, message: "provider must be one of; token must be a string")
            )
        }
    }

    func testErrorWithoutBody() async {
        let mock = Mock { _ in Reply(500, "not json") }
        do {
            _ = try await mock.api().state(accessToken: "t", deviceId: "d")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EYZFlowPushError, .server(status: 500, code: nil, message: nil))
        }
    }

    func testUnreadableSuccessIsInvalidResponse() async {
        let mock = Mock { _ in Reply(200, "{}") }
        do {
            _ = try await mock.api().state(accessToken: "t", deviceId: "d")
            XCTFail("expected an error")
        } catch {
            guard case .invalidResponse = error as? EYZFlowPushError else { return XCTFail("\(error)") }
        }
    }

    func testBaseURLWithPathAndStorefrontIdIsEncoded() async throws {
        let mock = Mock { _ in Reply(200, #"{"fcm_enabled":true}"#) }
        _ = try await mock.api(storefrontId: "a b", baseURL: "https://example.test/api").pushConfig()
        XCTAssertEqual(mock.requests[0].url.absoluteString, "https://example.test/api/v1/content/storefront/a%20b/push-config")
    }

    func testDefaultBaseURL() {
        XCTAssertEqual(EYZFlowPushAPI.defaultBaseURL.absoluteString, "https://api.eyzflow.com")
        let api = EYZFlowPushAPI(storefrontId: "sf")
        XCTAssertEqual(api.url(["push-token"]).absoluteString, "https://api.eyzflow.com/v1/content/storefront/sf/push-token")
    }

    func testErrorDescriptionsNameNoToken() {
        let text = EYZFlowPushError.server(status: 400, code: "token_required", message: "An fcm token is required.").description
        XCTAssertEqual(text, "The EYZFlow API answered 400 token_required: An fcm token is required.")
    }
}
