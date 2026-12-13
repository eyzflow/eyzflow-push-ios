#if os(iOS)
import EYZFlowPushCore
import FirebaseCore
import FirebaseMessaging
import UIKit
import UserNotifications

@_exported import EYZFlowPushCore

/// How the device's push token reaches the storefront.
public enum EYZFlowPushTransport: Equatable, Sendable {
    /// Through Firebase Cloud Messaging: the library registers the FCM
    /// token. The default.
    case firebase
    /// Straight through Apple, without Firebase: the library registers the
    /// raw APNs device token, which the app forwards from
    /// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` to
    /// `setAPNSToken(_:)`. `environment` nil reads it from the build
    /// (`ApnsEnvironment.current()`): sandbox for development-signed and
    /// debug builds, production otherwise.
    case apns(environment: ApnsEnvironment? = nil)
}

/// EYZFlow storefront push notifications for an iOS app.
///
/// Call `configure` in `application(_:didFinishLaunchingWithOptions:)`, then
/// `enable` once the viewer is signed in and wants notifications. The library
/// asks for the system permission, gets the push token (the FCM token, or in
/// direct APNs mode the APNs device token), registers it for the
/// signed-in viewer and keeps it registered when it changes. Campaign and
/// journey notifications show while the app is open, and a tap calls
/// `onOpen` or opens the notification's link. Every tap is reported to the
/// storefront, so the campaign or journey gets revenue credit.
public final class EYZFlowPush: NSObject, @unchecked Sendable {
    public static let shared = EYZFlowPush()

    /// What a tap on a campaign or journey notification gives the app.
    public typealias OpenHandler = @MainActor (EYZFlowPushMessage) -> Bool
    /// Problems the library meets on its own, such as a 401 when the push
    /// token changes. Never includes tokens.
    public typealias ErrorHandler = @MainActor (EYZFlowPushError) -> Void

    private let lock = NSLock()
    private var registrar: PushRegistrar?
    private var opens: PushOpenReporter?
    private var activeObserver: NSObjectProtocol?
    private var onOpen: OpenHandler?
    private var onError: ErrorHandler?
    private var presentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound, .badge]
    private var tokenWaitSeconds: Double = 15
    private var transport: EYZFlowPushTransport = .firebase
    /// The APNs device token in direct APNs mode.
    private let apnsTokens = ApnsTokenWaiter()
    /// The notification-center delegate the app had before `configure`;
    /// notifications that are not EYZFlow campaigns or journeys go to it.
    private weak var previousDelegate: UNUserNotificationCenterDelegate?

    override private init() {
        super.init()
    }

    // MARK: - Setup

    /// Sets the library up. Call it early in
    /// `application(_:didFinishLaunchingWithOptions:)`, so a tap that
    /// launched the app is not missed.
    ///
    /// - Parameters:
    ///   - storefrontId: The EYZFlow storefront id.
    ///   - accessToken: Gives the signed-in viewer's access token, or nil when
    ///     nobody is signed in. Called before every request.
    ///   - viewerKey: Gives a stable id of the signed-in viewer (your own
    ///     user id, not the access token), or nil when nobody is signed in.
    ///     With it, a rotated token is sent again only for the viewer who
    ///     turned notifications on, with no extra request. Without it, the
    ///     library asks the API first (`GET push-token`).
    ///   - apiBaseURL: The EYZFlow API, `https://api.eyzflow.com` by default.
    ///   - deviceId: Your own device id. Nil uses the EYZFlow players' id
    ///     (`UserDefaults` key `eyzflow.deviceId`), created on first use.
    ///   - locale: The language for notifications, such as `de`. Nil uses the
    ///     device's first preferred language.
    ///   - transport: `.firebase` (the default) registers the FCM token.
    ///     `.apns()` registers the raw APNs device token and never starts
    ///     Firebase; the app then forwards the device token to
    ///     `setAPNSToken(_:)`.
    ///   - handlesNotificationCenter: Makes the library the
    ///     `UNUserNotificationCenter` delegate. A delegate your app set before
    ///     still gets every notification that is not an EYZFlow campaign or
    ///     journey.
    ///     Pass false when your app sets its own delegate later, and forward
    ///     to `willPresent` and `didReceive` from it.
    ///   - presentation: How notifications show while the app is open.
    ///   - onOpen: Called on a tap on a campaign or journey notification.
    ///     Return true when you handled it; false (or no handler) opens the
    ///     link. The open is reported to the storefront either way.
    ///   - onError: Called for errors outside your own calls (token rotation).
    public func configure(
        storefrontId: String,
        accessToken: @escaping @Sendable () async -> String?,
        viewerKey: (@Sendable () async -> String?)? = nil,
        apiBaseURL: URL = EYZFlowPushAPI.defaultBaseURL,
        deviceId: String? = nil,
        locale: String? = nil,
        transport: EYZFlowPushTransport = .firebase,
        handlesNotificationCenter: Bool = true,
        presentation: UNNotificationPresentationOptions = [.banner, .list, .sound, .badge],
        onOpen: OpenHandler? = nil,
        onError: ErrorHandler? = nil
    ) {
        let deviceIds: EYZFlowPushDeviceIDStore = deviceId.map { MemoryPushDeviceIDStore($0) } ?? UserDefaultsPushDeviceIDStore()
        let api = EYZFlowPushAPI(storefrontId: storefrontId, baseURL: apiBaseURL)
        let tokenKind: PushTokenKind
        switch transport {
        case .firebase: tokenKind = .fcm
        case .apns(let environment): tokenKind = .apns(environment: environment ?? ApnsEnvironment.current())
        }
        let registrar = PushRegistrar(
            api: api,
            accessToken: accessToken,
            deviceIds: deviceIds,
            locale: locale ?? defaultPushLocale(),
            viewerKey: viewerKey,
            tokenKind: tokenKind
        )
        let opens = PushOpenReporter(api: api, accessToken: accessToken, deviceIds: deviceIds)
        lock.locked {
            self.registrar = registrar
            self.opens = opens
            self.onOpen = onOpen
            self.onError = onError
            self.presentationOptions = presentation
            self.transport = transport
        }
        if transport == .firebase {
            if FirebaseApp.app() == nil {
                FirebaseApp.configure()
            }
            Messaging.messaging().delegate = self
        }
        if handlesNotificationCenter {
            let center = UNUserNotificationCenter.current()
            if let current = center.delegate, current !== self {
                lock.locked { previousDelegate = current }
            }
            center.delegate = self
        }
        registerAtLaunch()
        observeActive()
        sendPendingOpens()
    }

    /// Opens tapped while nobody was signed in, or whose send failed, go out
    /// whenever the app comes to the front with a viewer signed in.
    private func observeActive() {
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.sendPendingOpens()
        }
        let previous = lock.locked { () -> NSObjectProtocol? in
            let previous = activeObserver
            activeObserver = observer
            return previous
        }
        if let previous { NotificationCenter.default.removeObserver(previous) }
    }

    private func sendPendingOpens() {
        guard let opens = lock.locked({ opens }) else { return }
        Task { await opens.flush() }
    }

    /// Apple asks apps to register for remote notifications at every launch.
    /// When the viewer allowed notifications before, this gives a fresh APNs
    /// token: to Firebase, so FCM token changes reach `tokenDidChange`, or in
    /// direct APNs mode to `setAPNSToken`, which registers it when it
    /// changed. It never shows the permission prompt.
    private func registerAtLaunch() {
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard Self.mayRegister(status) else { return }
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    private static func mayRegister(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    // MARK: - Viewer actions

    /// Asks for the notification permission (once; iOS remembers the
    /// answer), gets the push token and registers it for the signed-in
    /// viewer: the FCM token, or in direct APNs mode the APNs device token
    /// the app forwards to `setAPNSToken(_:)`.
    ///
    /// - Parameter marketingOptIn: The viewer's answer to "Get news and offers
    ///   as notifications?", when you asked it. Nil leaves it as it is (no
    ///   for a device that was not registered).
    /// - Throws: `notSignedIn` before any prompt when there is no access
    ///   token, `permissionDenied`, `fcmTokenUnavailable` (or
    ///   `apnsTokenUnavailable` in direct APNs mode), `unauthorized`, or the
    ///   API's error.
    @discardableResult
    public func enable(marketingOptIn: Bool? = nil) async throws -> ViewerPushState {
        let registrar = try configured()
        // Signed-in viewers only: check before the system prompt.
        guard await registrar.hasAccessToken() else { throw EYZFlowPushError.notSignedIn }

        let granted: Bool
        do {
            granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        } catch {
            throw EYZFlowPushError.permissionDenied
        }
        guard granted else { throw EYZFlowPushError.permissionDenied }

        sendPendingOpens()
        await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        let token: String
        switch registrar.tokenKind {
        case .fcm: token = try await fcmToken()
        case .apns: token = try await apnsTokens.next(timeout: lock.locked { tokenWaitSeconds })
        }
        return try await registrar.register(token: token, marketingOptIn: marketingOptIn)
    }

    /// Call it when a viewer signs in. It sends the opens of notifications
    /// tapped while nobody was signed in (from the last 24 hours), so their
    /// campaigns and journeys get revenue credit. Needs no `enable`. The
    /// library also sends them at launch and when the app becomes active.
    public func signedIn() async {
        guard let opens = lock.locked({ opens }) else { return }
        await opens.flush()
    }

    /// Sends the viewer's answer to "Get news and offers as notifications?".
    /// Throws `noPushToken` when `enable` has not run on this device.
    @discardableResult
    public func setConsent(_ marketingOptIn: Bool) async throws -> ViewerPushState {
        try await configured().setConsent(marketingOptIn)
    }

    /// The viewer's push state on this device, from the API.
    public func state() async throws -> ViewerPushState {
        try await configured().state()
    }

    /// Removes this device's token for the viewer: call it when they turn
    /// notifications off, and on sign-out before you drop their access
    /// token. The library stops registering rotated tokens at once.
    public func disable() async throws {
        try await configured().unregister()
    }

    /// For a sign-out where `disable` could not run because the access token
    /// is already gone: stops registering this device's token for whoever
    /// signs in next, without a request. Prefer `disable` before you drop
    /// the token, which also removes it on the server.
    public func signedOut() async {
        guard let registrar = lock.locked({ registrar }) else { return }
        await registrar.signedOut()
    }

    /// The storefront's push setup, no sign-in needed.
    public func pushConfig() async throws -> PushConfig {
        try await configured().api.pushConfig()
    }

    /// The system permission, without asking.
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// The device id sent as `x-device-id`.
    public func deviceId() async throws -> String {
        try await configured().deviceId()
    }

    /// Pass the token from
    /// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
    ///
    /// - Direct APNs mode (`transport: .apns()`): always needed. The library
    ///   registers the token for the viewer who turned notifications on,
    ///   and again whenever it changes.
    /// - Firebase mode: only for apps with Firebase's method swizzling off
    ///   (`FirebaseAppDelegateProxyEnabled` NO); it hands the token to
    ///   Firebase.
    public func setAPNSToken(_ deviceToken: Data) {
        let (mode, registrar) = lock.locked { (transport, self.registrar) }
        guard case .apns = mode else {
            Messaging.messaging().apnsToken = deviceToken
            return
        }
        let token = apnsTokenHex(deviceToken)
        let waiter = apnsTokens
        Task {
            await waiter.received(token)
            guard let registrar else { return }
            do {
                try await registrar.tokenDidChange(token)
            } catch {
                report(error)
            }
        }
    }

    /// Pass the error from
    /// `application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
    /// In direct APNs mode `enable` then fails at once with
    /// `apnsTokenUnavailable` instead of waiting; in Firebase mode it does
    /// nothing.
    public func failedToRegister(_ error: Error) {
        guard case .apns = lock.locked({ transport }) else { return }
        let reason = (error as NSError).localizedDescription
        let waiter = apnsTokens
        Task { await waiter.failed(reason) }
    }

    // MARK: - Notifications, for apps with their own delegate

    /// What to show for a notification that arrives while the app is open.
    public func willPresent(_ notification: UNNotification) -> UNNotificationPresentationOptions {
        lock.locked { presentationOptions }
    }

    /// Handles a tap: reports the open to the storefront, then calls
    /// `onOpen` or opens the link. Returns false, and does nothing, when the
    /// notification is not an EYZFlow campaign or journey.
    @discardableResult
    public func didReceive(_ response: UNNotificationResponse) -> Bool {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let message = EYZFlowPushMessage(userInfo: response.notification.request.content.userInfo)
        else { return false }
        let (handler, opens) = lock.locked { (onOpen, self.opens) }
        // On its own: a slow or failed report never holds up the link.
        if let opens {
            Task { await opens.opened(message) }
        }
        Task { @MainActor in
            if let handler, handler(message) { return }
            if let url = message.linkURL {
                EYZFlowPush.open(url)
            }
        }
        return true
    }

    /// Opens a notification's link: https in the browser (or the app that claims it
    /// as a universal link), an app link through iOS.
    @MainActor
    public static func open(_ url: URL) {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    // MARK: - Internals

    private func configured() throws -> PushRegistrar {
        guard let registrar = lock.locked({ registrar }) else { throw EYZFlowPushError.notConfigured }
        return registrar
    }

    /// The FCM token, once APNs has given its token to Firebase.
    private func fcmToken() async throws -> String {
        let messaging = Messaging.messaging()
        let deadline = Date().addingTimeInterval(lock.locked { tokenWaitSeconds })
        while messaging.apnsToken == nil {
            if Date() >= deadline {
                throw EYZFlowPushError.fcmTokenUnavailable(
                    "no APNs token. Check the Push Notifications capability and that this is a device or a simulator that supports push."
                )
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        do {
            return try await messaging.token()
        } catch {
            throw EYZFlowPushError.fcmTokenUnavailable((error as NSError).localizedDescription)
        }
    }

    private func report(_ error: Error) {
        guard let pushError = error as? EYZFlowPushError, let handler = lock.locked({ onError }) else { return }
        Task { @MainActor in handler(pushError) }
    }
}

private extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

extension EYZFlowPush: MessagingDelegate {
    public func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        // After a switch to direct APNs mode, FCM tokens are not sent.
        guard let fcmToken, let registrar = lock.locked({ registrar }), registrar.tokenKind == .fcm else { return }
        Task {
            do {
                try await registrar.tokenDidChange(fcmToken)
            } catch {
                report(error)
            }
        }
    }
}

extension EYZFlowPush: UNUserNotificationCenterDelegate {
    /// Campaigns and journeys show as `presentation` says. Other notifications go to the
    /// app's earlier delegate when it handles them; without one they show
    /// as iOS would (not at all while the app is open).
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if EYZFlowPushMessage(userInfo: notification.request.content.userInfo) != nil {
            completionHandler(willPresent(notification))
            return
        }
        if let previous = lock.locked({ previousDelegate }),
           previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))) {
            previous.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
            return
        }
        completionHandler([])
    }

    /// Taps on campaigns and journeys are handled here; any other response goes to the
    /// app's earlier delegate when it has one.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if didReceive(response) {
            completionHandler()
            return
        }
        if let previous = lock.locked({ previousDelegate }),
           previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))) {
            previous.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
            return
        }
        completionHandler()
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        guard let previous = lock.locked({ previousDelegate }),
              previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:openSettingsFor:)))
        else { return }
        previous.userNotificationCenter?(center, openSettingsFor: notification)
    }
}
#endif
