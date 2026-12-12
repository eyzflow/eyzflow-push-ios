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
