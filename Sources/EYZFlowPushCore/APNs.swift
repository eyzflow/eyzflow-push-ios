import Foundation

/// The APNs environment a device token belongs to. A token from one
/// environment is refused by the other, so the storefront must send to the
/// one the app registered with.
public enum ApnsEnvironment: String, Equatable, Sendable, CaseIterable {
    /// App Store, TestFlight and Ad Hoc builds.
    case production
    /// Builds signed with a development profile (`aps-environment`
    /// `development`), which is what Xcode runs on a device, and the
    /// simulator.
    case sandbox

    /// The environment of this build:
    ///
    /// 1. `aps-environment` in the app's `embedded.mobileprovision`:
    ///    `development` is sandbox, `production` is production;
    /// 2. without a profile, the simulator and debug builds are sandbox;
    /// 3. otherwise production (App Store and TestFlight builds carry no
    ///    profile).
    public static func current(bundle: Bundle = .main) -> ApnsEnvironment {
        let profile = bundle.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return resolve(provisioningProfile: profile, isSimulator: simulator, isDebugBuild: debug)
    }

    /// `current()` as a pure function, for tests.
    public static func resolve(provisioningProfile: Data?, isSimulator: Bool, isDebugBuild: Bool) -> ApnsEnvironment {
        if let profile = provisioningProfile, let fromProfile = fromProvisioningProfile(profile) {
            return fromProfile
        }
        return isSimulator || isDebugBuild ? .sandbox : .production
    }

    /// `aps-environment` from a provisioning profile, nil when it has none.
    /// The profile is a signed container with its plist inside as plain
    /// text, so the plist is cut out and read, not the whole file.
    public static func fromProvisioningProfile(_ data: Data) -> ApnsEnvironment? {
        // Latin-1 reads any bytes; the signature around the plist is binary.
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.upperBound..<text.endIndex)
        else { return nil }
        let plistText = String(text[start.lowerBound..<end.upperBound])
        guard let plistData = plistText.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let value = entitlements["aps-environment"] as? String
        else { return nil }
        switch value.lowercased() {
        case "development": return .sandbox
        case "production": return .production
        default: return nil
        }
    }
}

/// The device token from
/// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` as the
/// API takes it: lower-case hex.
public func apnsTokenHex(_ deviceToken: Data) -> String {
    deviceToken.map { String(format: "%02x", $0) }.joined()
}

/// Which token this device registers: an FCM registration token, or the raw
/// APNs device token straight from Apple.
public enum PushTokenKind: Equatable, Sendable {
    case fcm
    /// `environment` nil leaves it to the storefront's own setting.
    case apns(environment: ApnsEnvironment?)
}

/// Holds the APNs device token for whoever waits for it: `enable()` asks
/// for one and waits until the app forwards it from
/// `didRegisterForRemoteNotificationsWithDeviceToken`, or forwards the
/// failure, or the time is up.
public actor ApnsTokenWaiter {
    /// The latest token Apple gave in this process, as hex.
    public private(set) var token: String?
    private var waiters: [UUID: CheckedContinuation<String, Error>] = [:]

    public init() {}

    /// Apple gave a token: every waiter gets it.
    public func received(_ token: String) {
        self.token = token
        let waiting = waiters
        waiters = [:]
        for continuation in waiting.values { continuation.resume(returning: token) }
    }

    /// Registering failed: every waiter gets the error. A token Apple gave
    /// before stays.
    public func failed(_ reason: String) {
        let waiting = waiters
        waiters = [:]
        for continuation in waiting.values {
            continuation.resume(throwing: EYZFlowPushError.apnsTokenUnavailable(reason))
        }
    }

    /// Forgets the token, before asking Apple for a fresh one.
    public func reset() {
        token = nil
    }

    /// The token once Apple gives it, within `timeout` seconds. With
    /// `fresh` false a token already given returns at once.
    public func next(timeout: TimeInterval, fresh: Bool = false) async throws -> String {
        if !fresh, let token { return token }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
            await self?.timeOut(id)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = continuation
        }
    }

    private func timeOut(_ id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        continuation.resume(throwing: EYZFlowPushError.apnsTokenUnavailable(
            "Apple gave no device token in time. Check the Push Notifications capability, and that the app forwards "
                + "application(_:didRegisterForRemoteNotificationsWithDeviceToken:) to EYZFlowPush.shared.setAPNSToken(_:)."
        ))
    }
}
