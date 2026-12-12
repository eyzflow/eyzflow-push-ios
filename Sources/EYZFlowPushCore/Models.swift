import Foundation

/// `GET /v1/content/storefront/{id}/push-config`: what the storefront has set
/// up in the dashboard's Push settings.
public struct PushConfig: Equatable, Sendable, Decodable {
    /// The VAPID public key for the website; nil when it has no Web Push.
    public let webPushPublicKey: String?
    /// Whether the storefront sends to the apps' FCM tokens.
    public let fcmEnabled: Bool

    public init(webPushPublicKey: String?, fcmEnabled: Bool) {
        self.webPushPublicKey = webPushPublicKey
        self.fcmEnabled = fcmEnabled
    }

    enum CodingKeys: String, CodingKey {
        case webPushPublicKey = "web_push_public_key"
        case fcmEnabled = "fcm_enabled"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        webPushPublicKey = try c.decodeIfPresent(String.self, forKey: .webPushPublicKey)
        fcmEnabled = try c.decodeIfPresent(Bool.self, forKey: .fcmEnabled) ?? false
    }
}

/// The signed-in viewer's push state on this device.
public struct ViewerPushState: Equatable, Sendable, Decodable {
    /// This device has a push token on the storefront.
    public let registered: Bool
    /// The viewer agreed to news and offers as notifications on this device.
    public let marketingOptIn: Bool

    public init(registered: Bool, marketingOptIn: Bool) {
        self.registered = registered
        self.marketingOptIn = marketingOptIn
    }

    enum CodingKeys: String, CodingKey {
        case registered
        case marketingOptIn = "marketing_opt_in"
    }
}

/// The body of `PUT .../push-token`.
public struct PushTokenRegistration: Equatable, Sendable {
    public enum Provider: String, Sendable {
        case fcm
        case webPush = "web_push"
    }

    /// A Web Push subscription, as `PushSubscription.toJSON()` gives it.
    public struct WebPushSubscription: Equatable, Sendable {
        public var endpoint: String
        public var p256dh: String
        public var auth: String

        public init(endpoint: String, p256dh: String, auth: String) {
            self.endpoint = endpoint
            self.p256dh = p256dh
            self.auth = auth
        }
    }

    public var provider: Provider
    public var token: String?
    public var subscription: WebPushSubscription?
    /// The language notifications should be in, such as `de`.
    public var locale: String?
    /// `ios` for this library.
    public var platform: String?
    /// The viewer's consent; nil leaves it as it is (false for a new token).
    public var marketingOptIn: Bool?

    /// An FCM registration token.
    public static func fcm(
        token: String,
        locale: String? = nil,
        platform: String? = "ios",
        marketingOptIn: Bool? = nil
    ) -> PushTokenRegistration {
        PushTokenRegistration(
            provider: .fcm, token: token, subscription: nil,
            locale: locale, platform: platform, marketingOptIn: marketingOptIn
        )
    }

    /// A browser's Web Push subscription.
    public static func webPush(
        _ subscription: WebPushSubscription,
        locale: String? = nil,
        platform: String? = "web",
        marketingOptIn: Bool? = nil
    ) -> PushTokenRegistration {
        PushTokenRegistration(
            provider: .webPush, token: nil, subscription: subscription,
            locale: locale, platform: platform, marketingOptIn: marketingOptIn
        )
    }

    /// The JSON object sent. Optional fields that are nil are left out.
    public var jsonObject: [String: Any] {
        var body: [String: Any] = ["provider": provider.rawValue]
        if let token { body["token"] = token }
        if let subscription {
            body["subscription"] = [
                "endpoint": subscription.endpoint,
                "keys": ["p256dh": subscription.p256dh, "auth": subscription.auth],
            ]
        }
        if let locale { body["locale"] = locale }
        if let platform { body["platform"] = platform }
        if let marketingOptIn { body["marketing_opt_in"] = marketingOptIn }
        return body
    }
}

/// The language code to send as `locale`: the first preferred language, such
/// as `de` for `de-AT`.
public func defaultPushLocale(_ preferred: [String] = Locale.preferredLanguages) -> String? {
    guard let first = preferred.first, !first.isEmpty else { return nil }
    let code = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? first
    return code.lowercased()
}
