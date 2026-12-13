import XCTest
@testable import EYZFlowPushCore

final class PushMessageTests: XCTestCase {
    func testReadsAnFCMCampaign() throws {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "New", "body": "Films"], "mutable-content": 1],
            "fcm_options": ["image": "https://cdn.example.test/a.png"],
            "gcm.message_id": "123",
            "google.c.a.e": "1",
            "campaign_id": "c-1",
            "link": "https://www.example.test/title/abc",
        ]
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: userInfo))
        XCTAssertEqual(message.campaignId, "c-1")
        XCTAssertEqual(message.link, "https://www.example.test/title/abc")
        XCTAssertEqual(message.linkURL?.absoluteString, "https://www.example.test/title/abc")
        XCTAssertEqual(message.imageURL?.absoluteString, "https://cdn.example.test/a.png")
        XCTAssertEqual(message.data, ["campaign_id": "c-1", "link": "https://www.example.test/title/abc"])
    }

    func testNotACampaign() {
        XCTAssertNil(EYZFlowPushMessage(userInfo: ["aps": [:], "link": "https://x.test"]))
        XCTAssertNil(EYZFlowPushMessage(userInfo: ["campaign_id": ""]))
    }

    func testEmptyLinkOpensNothing() throws {
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: ["campaign_id": "c", "link": ""]))
        XCTAssertNil(message.linkURL)
        XCTAssertEqual(message.link, "")
    }

    func testLinks() {
        XCTAssertEqual(EYZFlowPushMessage.openableURL("myapp://title/1")?.absoluteString, "myapp://title/1")
        XCTAssertNotNil(EYZFlowPushMessage.openableURL(" https://example.test/a "))
        XCTAssertNil(EYZFlowPushMessage.openableURL("http://example.test"))
        XCTAssertNil(EYZFlowPushMessage.openableURL("javascript:alert(1)"))
        XCTAssertNil(EYZFlowPushMessage.openableURL("file:///etc/hosts"))
        XCTAssertNil(EYZFlowPushMessage.openableURL("/relative"))
        XCTAssertNil(EYZFlowPushMessage.openableURL("https:///nohost"))
        XCTAssertTrue(EYZFlowPushMessage.isWebLink(URL(string: "https://a.test")!))
        XCTAssertFalse(EYZFlowPushMessage.isWebLink(URL(string: "myapp://x")!))
    }

    func testImageURL() {
        XCTAssertEqual(EYZFlowPushMessage.imageURL(in: ["image": "https://a.test/i.jpg"])?.absoluteString, "https://a.test/i.jpg")
        XCTAssertNil(EYZFlowPushMessage.imageURL(in: ["fcm_options": ["image": "http://a.test/i.jpg"]]))
        XCTAssertNil(EYZFlowPushMessage.imageURL(in: [:]))
    }

    func testImageFileExtension() {
        let url = URL(string: "https://a.test/image")!
        XCTAssertEqual(notificationImageFileExtension(mimeType: "image/png", url: url), "png")
        XCTAssertEqual(notificationImageFileExtension(mimeType: "image/gif; charset=binary", url: url), "gif")
        XCTAssertEqual(notificationImageFileExtension(mimeType: "image/jpeg", url: url), "jpg")
        XCTAssertEqual(notificationImageFileExtension(mimeType: nil, url: URL(string: "https://a.test/x.PNG")!), "png")
        XCTAssertEqual(notificationImageFileExtension(mimeType: "application/octet-stream", url: url), "jpg")
    }
}

final class PushMessageJourneyTests: XCTestCase {
    func testReadsAJourneyStep() throws {
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: [
            "aps": [:],
            "journey_id": "j-1",
            "journey_step_id": "step-2",
            "link": "https://www.example.test/title/abc",
        ]))
        XCTAssertEqual(message.campaignId, "")
        XCTAssertEqual(message.journeyId, "j-1")
        XCTAssertEqual(message.journeyStepId, "step-2")
        XCTAssertEqual(message.linkURL?.absoluteString, "https://www.example.test/title/abc")
        XCTAssertEqual(message.openRef, .journey("j-1", stepId: "step-2"))
    }

    func testCampaignOpenRef() throws {
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: ["campaign_id": "c-1"]))
        XCTAssertNil(message.journeyId)
        XCTAssertNil(message.journeyStepId)
        XCTAssertEqual(message.openRef, .campaign("c-1"))
    }

    func testJourneyWithoutStepHasNoOpenRef() throws {
        let message = try XCTUnwrap(EYZFlowPushMessage(userInfo: ["journey_id": "j-1"]))
        XCTAssertNil(message.openRef)
        XCTAssertNil(EYZFlowPushMessage(userInfo: ["journey_step_id": "s-1"]))
        XCTAssertNil(EYZFlowPushMessage(userInfo: ["journey_id": " ", "journey_step_id": "s-1"]))
    }

    func testOpenRefBodies() throws {
        func body(_ ref: PushOpenRef) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ref.jsonObject, options: [.sortedKeys]), as: UTF8.self)
        }
        XCTAssertEqual(try body(.campaign("c-1")), #"{"campaign_id":"c-1"}"#)
        XCTAssertEqual(try body(.journey("j-1", stepId: "s-1")), #"{"journey_id":"j-1","journey_step_id":"s-1"}"#)
    }

    func testOpenRefCodableRoundTrip() throws {
        for ref in [PushOpenRef.campaign("c-1"), .journey("j-1", stepId: "s-1")] {
            let data = try JSONEncoder().encode(ref)
            XCTAssertEqual(try JSONDecoder().decode(PushOpenRef.self, from: data), ref)
        }
    }
}
