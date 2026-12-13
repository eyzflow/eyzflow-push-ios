import Foundation

/// An EYZFlow notification, from a campaign or a journey, read from its
/// `userInfo`.
///
/// Through Firebase the API sends `data` as `{ "campaign_id": "<uuid>", "link": "<url or empty>" }`
/// for a campaign, and `{ "journey_id": "<uuid>", "journey_step_id": "<id>",
/// "link": "<url or empty>" }` for a journey step, and, with an image,
/// `fcm_options.image`. Straight through Apple (direct APNs) the same keys
/// sit at the top level of the payload beside `aps`, and the image is a
/// top-level `image`; both read the same.
public struct EYZFlowPushMessage: Equatable, Sendable {
    /// The campaign that sent it; empty for a journey notification.
    public let campaignId: String
    /// The journey that sent it; nil for a campaign notification.
    public let journeyId: String?
    /// The journey step that sent it; nil for a campaign notification.
    public let journeyStepId: String?
    /// The link as sent; empty when the notification has none.
    public let link: String
    /// `link` when the library may open it: an https URL or an app link
    /// (custom scheme). Nil for an empty, plain http or unsafe link.
    public let linkURL: URL?
    /// The https image, when the notification has one.
    public let imageURL: URL?
    /// Every string value of the payload except `aps`, `fcm_options` and
    /// Firebase's own `gcm.` and `google.` keys.
    public let data: [String: String]

    /// Nil when `userInfo` is not an EYZFlow notification (neither a
    /// `campaign_id` nor a `journey_id`).
    public init?(userInfo: [AnyHashable: Any]) {
        var data: [String: String] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String else { continue }
            if key == "aps" || key == "fcm_options" || key.hasPrefix("gcm.") || key.hasPrefix("google.") { continue }
            if let text = value as? String { data[key] = text }
        }
        let campaignId = Self.nonEmpty(data["campaign_id"])
        let journeyId = Self.nonEmpty(data["journey_id"])
        guard campaignId != nil || journeyId != nil else { return nil }
        self.campaignId = campaignId ?? ""
        self.journeyId = campaignId == nil ? journeyId : nil
        journeyStepId = campaignId == nil ? Self.nonEmpty(data["journey_step_id"]) : nil
        link = data["link"] ?? ""
        linkURL = Self.openableURL(link)
        imageURL = Self.imageURL(in: userInfo)
        self.data = data
    }

    /// What a tap reports to the storefront, so the campaign or journey gets
    /// revenue credit: the campaign, or the journey and its step. Nil when
    /// the journey step id is missing.
    public var openRef: PushOpenRef? {
        if !campaignId.isEmpty { return .campaign(campaignId) }
        if let journeyId, let journeyStepId { return .journey(journeyId, stepId: journeyStepId) }
        return nil
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// The image of a notification: `fcm_options.image`, else a top-level
    /// `image`. Https only.
    public static func imageURL(in userInfo: [AnyHashable: Any]) -> URL? {
        let fromOptions = (userInfo["fcm_options"] as? [AnyHashable: Any])?["image"] as? String
        let candidate = fromOptions ?? (userInfo["image"] as? String)
        guard let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil
        else { return nil }
        return url
    }

    /// `link` as a URL the library may open: https, or an app's own scheme.
    /// Plain http and schemes that run or read things (`javascript`, `data`,
    /// `file`, `about`) are refused.
    public static func openableURL(_ link: String) -> URL? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "https" { return url.host == nil ? nil : url }
        if ["http", "javascript", "data", "file", "about", "blob", "vbscript"].contains(scheme) { return nil }
        return url
    }

    /// Whether `url` is a web link (opened in the browser or a universal-link
    /// app) rather than an app's own scheme.
    public static func isWebLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
    }
}

/// The file extension a downloaded notification image is saved with:
/// `jpg`, `png` or `gif`, which notification attachments show.
public func notificationImageFileExtension(mimeType: String?, url: URL) -> String {
    switch mimeType?.lowercased().split(separator: ";").first.map({ $0.trimmingCharacters(in: .whitespaces) }) {
    case "image/png": return "png"
    case "image/gif": return "gif"
    case "image/jpeg", "image/jpg", "image/pjpeg": return "jpg"
    default: break
    }
    switch url.pathExtension.lowercased() {
    case "png": return "png"
    case "gif": return "gif"
    default: return "jpg"
    }
}
