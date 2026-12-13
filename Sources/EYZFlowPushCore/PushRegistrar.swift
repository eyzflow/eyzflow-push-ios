import Foundation

/// Gives the viewer's current access token, or nil when nobody is signed in.
/// Called before every request, so it may refresh an expired token.
public typealias AccessTokenProvider = @Sendable () async -> String?

/// Gives a stable id of the signed-in viewer (your own user id, never the
/// access token), or nil when nobody is signed in.
public typealias ViewerKeyProvider = @Sendable () async -> String?

/// Remembers whether this device registered for push on a storefront, and
/// for which viewer, so a rotated push token is sent again after a restart,
/// and only for that viewer.
public protocol PushRegistrationFlagStore: Sendable {
    func isRegistered() async -> Bool
    func setRegistered(_ registered: Bool) async
    /// The viewer key of the viewer who registered, when the app gives one.
    func viewerKey() async -> String?
    func setViewerKey(_ key: String?) async
}

/// In memory, for tests.
public actor MemoryPushRegistrationFlagStore: PushRegistrationFlagStore {
    private var registered: Bool
    private var key: String?

    public init(_ registered: Bool = false, viewerKey: String? = nil) {
        self.registered = registered
        key = viewerKey
    }

    public func isRegistered() -> Bool { registered }
    public func setRegistered(_ registered: Bool) { self.registered = registered }
    public func viewerKey() -> String? { key }
    public func setViewerKey(_ key: String?) { self.key = key }
}

/// In `UserDefaults` under `eyzflow.push.registered.<storefrontId>`, and the
/// viewer key under the same key with `.viewer` added.
public final class UserDefaultsPushRegistrationFlagStore: PushRegistrationFlagStore, @unchecked Sendable {
    public let key: String
    public let suiteName: String?

    public init(storefrontId: String, suiteName: String? = nil) {
        key = "eyzflow.push.registered.\(storefrontId)"
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    private var viewerDefaultsKey: String { key + ".viewer" }

    public func isRegistered() -> Bool { defaults.bool(forKey: key) }

    public func setRegistered(_ registered: Bool) {
        if registered { defaults.set(true, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    public func viewerKey() -> String? { defaults.string(forKey: viewerDefaultsKey) }

    public func setViewerKey(_ key: String?) {
        if let key { defaults.set(key, forKey: viewerDefaultsKey) } else { defaults.removeObject(forKey: viewerDefaultsKey) }
    }
}

/// The push state of this device for the signed-in viewer: registers the push
/// token (an FCM token, or the raw APNs device token in direct APNs mode),
/// sends it again when it changes, and sends the viewer's consent.
///
/// It never sends a request without an access token, and never retries a 401.
public actor PushRegistrar {
    public let api: EYZFlowPushAPI
    private let accessToken: AccessTokenProvider
    private let deviceIds: EYZFlowPushDeviceIDStore
    private let flag: PushRegistrationFlagStore
    private let locale: String?
    private let platform: String
    private let viewerKey: ViewerKeyProvider?
    /// What `register` and `tokenDidChange` send: FCM tokens or APNs tokens.
    public nonisolated let tokenKind: PushTokenKind

    /// The last token the API accepted from this process.
    public private(set) var registeredToken: String?
    /// The latest token the platform gave, sent or not.
    public private(set) var currentToken: String?

    public init(
        api: EYZFlowPushAPI,
        accessToken: @escaping AccessTokenProvider,
        deviceIds: EYZFlowPushDeviceIDStore = UserDefaultsPushDeviceIDStore(),
        flag: PushRegistrationFlagStore? = nil,
        locale: String? = defaultPushLocale(),
        platform: String = "ios",
        viewerKey: ViewerKeyProvider? = nil,
        tokenKind: PushTokenKind = .fcm
    ) {
        self.api = api
        self.accessToken = accessToken
        self.deviceIds = deviceIds
        self.flag = flag ?? UserDefaultsPushRegistrationFlagStore(storefrontId: api.storefrontId)
        self.locale = locale
        self.platform = platform
        self.viewerKey = viewerKey
        self.tokenKind = tokenKind
    }

    /// The device id sent as `x-device-id`.
    public func deviceId() async -> String {
        await deviceIds.read()
    }

    /// Whether the app gives an access token now (a viewer is signed in).
    public func hasAccessToken() async -> Bool {
        guard let bearer = await accessToken() else { return false }
        return !bearer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether this device registered and has not been disabled since.
    public func isRegistered() async -> Bool {
        await flag.isRegistered()
    }

    /// Saves `token` for the viewer. `marketingOptIn` nil leaves the consent as
    /// it is (false for a new token).
    @discardableResult
    public func register(token: String, marketingOptIn: Bool? = nil) async throws -> ViewerPushState {
        currentToken = token
        let (bearer, device) = try await credentials()
        let state = try await api.register(
            registration(token: token, marketingOptIn: marketingOptIn),
            accessToken: bearer,
            deviceId: device
        )
        registeredToken = token
        await remember(state.registered)
        return state
    }

    /// The platform gave a token (at every launch, and when it rotates). When
    /// this device is registered and the token is new, it is sent again with
    /// the consent left as it is. Returns nil when nothing was sent: not
    /// registered, the same token, or nobody signed in.
    ///
    /// It only sends for the viewer who turned notifications on, never for
    /// another viewer signed in on this device:
    /// - with a `viewerKey` provider, it sends only when the signed-in
    ///   viewer's key is the one that registered; for another viewer it sends
    ///   nothing and keeps the registration for when the first one is back;
    /// - without one, it first asks the API (`GET push-token`) whether the
    ///   signed-in viewer has a token on this device. When they have none it
    ///   forgets the registration and throws `noPushToken`: the app should
    ///   call `enable` again if this viewer wants notifications (their token
    ///   may also have been removed on the server after the push service
    ///   dropped it).
    @discardableResult
    public func tokenDidChange(_ token: String) async throws -> ViewerPushState? {
        currentToken = token
        guard await flag.isRegistered(), token != registeredToken else { return nil }
        do {
            if let viewerKey {
                guard let current = await viewerKey(), current == (await flag.viewerKey()) else { return nil }
            } else {
                // `state` clears the flag when this viewer has no token here.
                guard try await state().registered else { throw EYZFlowPushError.noPushToken }
            }
            return try await register(token: token, marketingOptIn: nil)
        } catch EYZFlowPushError.notSignedIn {
            return nil
        }
    }

    /// The body `register` sends for `token`, by `tokenKind`.
    public func registration(token: String, marketingOptIn: Bool?) -> PushTokenRegistration {
        switch tokenKind {
        case .fcm:
            .fcm(token: token, locale: locale, platform: platform, marketingOptIn: marketingOptIn)
        case .apns(let environment):
            .apns(token: token, environment: environment, locale: locale, platform: platform, marketingOptIn: marketingOptIn)
        }
    }

    /// The viewer's answer to "Get news and offers as notifications?".
    @discardableResult
    public func setConsent(_ marketingOptIn: Bool) async throws -> ViewerPushState {
        let (bearer, device) = try await credentials()
        return try await api.setConsent(marketingOptIn, accessToken: bearer, deviceId: device)
    }

    /// The viewer's push state on this device, from the API.
    public func state() async throws -> ViewerPushState {
        let (bearer, device) = try await credentials()
        let state = try await api.state(accessToken: bearer, deviceId: device)
        await remember(state.registered)
        return state
    }

    /// Removes this device's token. Locally it stops re-registering at once,
    /// even when the request fails; call it before you clear the viewer's
    /// session, as it needs their access token.
    public func unregister() async throws {
        await signedOut()
        let (bearer, device) = try await credentials()
        try await api.unregister(accessToken: bearer, deviceId: device)
    }

    /// Forgets the registration on this device without a request: for a
    /// sign-out where `unregister` could not run (the access token was
    /// already gone). The next viewer is not registered until they enable
    /// notifications themselves (or `state()` finds a token of theirs on this
    /// device). The old viewer's token stays on the server until the push
    /// service drops it.
    public func signedOut() async {
        await flag.setRegistered(false)
        await flag.setViewerKey(nil)
        registeredToken = nil
    }

    /// Saves whether the signed-in viewer is registered here, and who they
    /// are. With viewer keys, another viewer's "not registered" leaves the
    /// registration of the viewer who turned notifications on alone.
    private func remember(_ registered: Bool) async {
        let current = await viewerKey?()
        if registered {
            await flag.setRegistered(true)
            if viewerKey != nil { await flag.setViewerKey(current) }
            return
        }
        if viewerKey != nil, let stored = await flag.viewerKey(), stored != current { return }
        await flag.setRegistered(false)
        await flag.setViewerKey(nil)
    }

    private func credentials() async throws -> (String, String) {
        guard let bearer = await accessToken()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bearer.isEmpty
        else { throw EYZFlowPushError.notSignedIn }
        return (bearer, await deviceIds.read())
    }
}
