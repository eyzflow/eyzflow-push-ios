import Foundation

/// What went wrong. Messages never include access tokens or push tokens.
public enum EYZFlowPushError: Error, Equatable, Sendable, CustomStringConvertible {
    /// `configure` was not called.
    case notConfigured
    /// The app gave no viewer access token: nothing was sent. Push is for
    /// signed-in viewers only.
    case notSignedIn
    /// The API answered 401: the access token was refused. Not retried; get
    /// a fresh token and call again.
    case unauthorized
    /// `404 no_push_token`: this device has no token yet. Call `enable` first.
    case noPushToken
    /// The viewer did not allow notifications in the system prompt or Settings.
    case permissionDenied
    /// No FCM token: APNs or Firebase did not give one in time.
    case fcmTokenUnavailable(String)
    /// No APNs device token (direct APNs mode): Apple did not give one in
    /// time, or registering failed.
    case apnsTokenUnavailable(String)
    /// The API refused the request. `code` is the API's error code, such as
    /// `push_not_configured`, `token_required`, `invalid_endpoint`,
    /// `unknown_push_service` or `invalid_subscription_keys`.
    case server(status: Int, code: String?, message: String?)
    /// The answer was not what the library expects.
    case invalidResponse(String)
    /// No answer: offline, timed out or cancelled.
    case network(String)

    /// The API's error code, when it sent one.
    public var code: String? {
        switch self {
        case .noPushToken: "no_push_token"
        case .server(_, let code, _): code
        default: nil
        }
    }

    public var description: String {
        switch self {
        case .notConfigured: "EYZFlowPush is not configured. Call configure first."
        case .notSignedIn: "No viewer is signed in, so nothing was sent."
        case .unauthorized: "The viewer's access token was refused (401)."
        case .noPushToken: "This device has no push token. Enable notifications first."
        case .permissionDenied: "Notifications are not allowed for this app."
        case .fcmTokenUnavailable(let reason): "No FCM token: \(reason)"
        case .apnsTokenUnavailable(let reason): "No APNs device token: \(reason)"
        case .server(let status, let code, let message):
            "The EYZFlow API answered \(status)" + (code.map { " \($0)" } ?? "") + (message.map { ": \($0)" } ?? "")
        case .invalidResponse(let reason): "Unexpected answer from the EYZFlow API: \(reason)"
        case .network(let reason): "The EYZFlow API could not be reached: \(reason)"
        }
    }
}
