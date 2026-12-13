import Foundation

/// `GET /v1/content/storefront/{id}/push-config`: what the storefront has set
/// up in the dashboard's Push settings.
public struct PushConfig: Equatable, Sendable, Decodable {
    /// The VAPID public key for the website; nil when it has no Web Push.
    public let webPushPublicKey: String?
    /// Whether the storefront sends to the apps' FCM tokens.
    public let fcmEnabled: Bool
    /// Whether the storefront sends straight to Apple, to raw APNs device
    /// tokens (direct APNs mode).
    public let apnsEnabled: Bool

    public init(webPushPublicKey: String?, fcmEnabled: Bool, apnsEnabled: Bool = false) {
        self.webPushPublicKey = webPushPublicKey
        self.fcmEnabled = fcmEnabled
        self.apnsEnabled = apnsEnabled
    }

    enum CodingKeys: String, CodingKey {
        case webPushPublicKey = "web_push_public_key"
        case fcmEnabled = "fcm_enabled"
        case apnsEnabled = "apns_enabled"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        webPushPublicKey = try c.decodeIfPresent(String.self, forKey: .webPushPublicKey)
        fcmEnabled = try c.decodeIfPresent(Bool.self, forKey: .fcmEnabled) ?? false
        apnsEnabled = try c.decodeIfPresent(Bool.self, forKey: .apnsEnabled) ?? false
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
        /// A raw APNs device token, sent straight to Apple.
        case apns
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
    /// For `apns`: the environment the token is from. Nil leaves it to the
    /// storefront's own APNs setting.
    public var apnsEnvironment: ApnsEnvironment?

    public init(
        provider: Provider,
        token: String?,
        subscription: WebPushSubscription?,
        locale: String?,
        platform: String?,
        marketingOptIn: Bool?,
        apnsEnvironment: ApnsEnvironment? = nil
    ) {
        self.provider = provider
        self.token = token
        self.subscription = subscription
        self.locale = locale
        self.platform = platform
        self.marketingOptIn = marketingOptIn
        self.apnsEnvironment = apnsEnvironment
    }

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

    /// A raw APNs device token as lower-case hex (`apnsTokenHex`), for an
    /// app that sends straight to Apple.
    public static func apns(
        token: String,
        environment: ApnsEnvironment?,
        locale: String? = nil,
        platform: String? = "ios",
        marketingOptIn: Bool? = nil
    ) -> PushTokenRegistration {
        PushTokenRegistration(
            provider: .apns, token: token, subscription: nil,
            locale: locale, platform: platform, marketingOptIn: marketingOptIn,
            apnsEnvironment: environment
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
        if provider == .apns, let apnsEnvironment { body["apns_environment"] = apnsEnvironment.rawValue }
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
