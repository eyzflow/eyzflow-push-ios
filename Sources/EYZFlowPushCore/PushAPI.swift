import Foundation

/// The EYZFlow storefront push endpoints, one storefront. Stateless: every
/// call takes the viewer's access token and the device id it should send.
///
/// Prefer `PushRegistrar`, which reads the token and device id for you and
/// keeps registering when the push token changes.
public struct EYZFlowPushAPI: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.eyzflow.com")!

    public let baseURL: URL
    public let storefrontId: String
    public let session: URLSession

    public init(storefrontId: String, baseURL: URL = EYZFlowPushAPI.defaultBaseURL, session: URLSession = .shared) {
        self.storefrontId = storefrontId
        self.baseURL = baseURL
        self.session = session
    }

    /// `GET /v1/content/storefront/{id}/push-config`. No sign-in needed.
    public func pushConfig() async throws -> PushConfig {
        let request = makeRequest("GET", ["push-config"])
        return try await decode(PushConfig.self, from: send(request))
    }

    /// `PUT .../push-token`: saves this device's token. Call it again whenever
    /// the token rotates.
    public func register(
        _ registration: PushTokenRegistration,
        accessToken: String,
        deviceId: String
    ) async throws -> ViewerPushState {
        let request = makeRequest(
            "PUT", ["push-token"], accessToken: accessToken, deviceId: deviceId,
            body: registration.jsonObject
        )
        return try await decode(ViewerPushState.self, from: send(request))
    }

    /// `PUT .../push-token/consent`. Throws `noPushToken` before `register`.
    public func setConsent(
        _ marketingOptIn: Bool,
        accessToken: String,
        deviceId: String
    ) async throws -> ViewerPushState {
        let request = makeRequest(
            "PUT", ["push-token", "consent"], accessToken: accessToken, deviceId: deviceId,
            body: ["marketing_opt_in": marketingOptIn]
        )
        return try await decode(ViewerPushState.self, from: send(request))
    }

    /// `GET .../push-token`.
    public func state(accessToken: String, deviceId: String) async throws -> ViewerPushState {
        let request = makeRequest("GET", ["push-token"], accessToken: accessToken, deviceId: deviceId)
        return try await decode(ViewerPushState.self, from: send(request))
    }

    /// `DELETE .../push-token` (204): this device gets no more notifications
    /// for the viewer.
    public func unregister(accessToken: String, deviceId: String) async throws {
        let request = makeRequest("DELETE", ["push-token"], accessToken: accessToken, deviceId: deviceId)
        _ = try await send(request)
    }

    /// `POST .../push-opens` (204): the viewer opened a notification, so its
    /// campaign or journey gets revenue credit. Repeats only move the
    /// last-opened time.
    public func reportOpen(_ ref: PushOpenRef, accessToken: String, deviceId: String) async throws {
        let request = makeRequest(
            "POST", ["push-opens"], accessToken: accessToken, deviceId: deviceId,
            body: ref.jsonObject
        )
        _ = try await send(request)
    }

    // MARK: - Requests

    func url(_ segments: [String]) -> URL {
        var url = baseURL
        for segment in ["v1", "content", "storefront", storefrontId] + segments {
            url.appendPathComponent(segment)
        }
        return url
    }

    func makeRequest(
        _ method: String,
        _ segments: [String],
        accessToken: String? = nil,
        deviceId: String? = nil,
        body: [String: Any]? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url(segments))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let deviceId {
            request.setValue(deviceId, forHTTPHeaderField: "x-device-id")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return request
    }

    func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw EYZFlowPushError.network((error as NSError).localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw EYZFlowPushError.invalidResponse("not an HTTP response")
        }
        if (200..<300).contains(http.statusCode) { return data }
        throw Self.error(status: http.statusCode, body: data)
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw EYZFlowPushError.invalidResponse("could not read \(T.self)")
        }
    }

    /// The error for a refused request. The API answers `{ code, message }`
    /// for its own refusals, and `{ statusCode, message: [...], error }` for
    /// a body it could not validate.
    static func error(status: Int, body: Data) -> EYZFlowPushError {
        if status == 401 { return .unauthorized }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let code = (object?["code"] as? String) ?? (object?["errorCode"] as? String)
        let message: String? = {
            if let text = object?["message"] as? String { return text }
            if let list = object?["message"] as? [String] { return list.joined(separator: "; ") }
            return nil
        }()
        if status == 404, code == "no_push_token" { return .noPushToken }
        return .server(status: status, code: code, message: message)
    }
}
