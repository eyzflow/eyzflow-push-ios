import Foundation

/// An EYZFlow campaign notification, read from its `userInfo`.
///
/// The API sends `data` as `{ "campaign_id": "<uuid>", "link": "<url or empty>" }`
/// and, with an image, `fcm_options.image`.
public struct EYZFlowPushMessage: Equatable, Sendable {
    /// The campaign that sent it.
    public let campaignId: String
    /// The link as sent; empty when the campaign has none.
    public let link: String
    /// `link` when the library may open it: an https URL or an app link
    /// (custom scheme). Nil for an empty, plain http or unsafe link.
    public let linkURL: URL?
    /// The https image, when the notification has one.
    public let imageURL: URL?
    /// Every string value of the payload except `aps`, `fcm_options` and
    /// Firebase's own `gcm.` and `google.` keys.
    public let data: [String: String]

    /// Nil when `userInfo` is not an EYZFlow campaign (no `campaign_id`).
    public init?(userInfo: [AnyHashable: Any]) {
        var data: [String: String] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String else { continue }
            if key == "aps" || key == "fcm_options" || key.hasPrefix("gcm.") || key.hasPrefix("google.") { continue }
            if let text = value as? String { data[key] = text }
        }
        guard let campaignId = data["campaign_id"], !campaignId.isEmpty else { return nil }
        self.campaignId = campaignId
        link = data["link"] ?? ""
        linkURL = Self.openableURL(link)
        imageURL = Self.imageURL(in: userInfo)
        self.data = data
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
