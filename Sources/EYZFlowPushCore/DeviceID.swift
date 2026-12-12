import Foundation

/// Keeps a stable id for this device, sent as `x-device-id` so the storefront
/// counts the device once. It is the same id the EYZFlow players send.
public protocol EYZFlowPushDeviceIDStore: Sendable {
    /// The stored id, created and stored on first use.
    func read() async -> String
}

/// An id for the life of the process, or the one the app passes in.
public actor MemoryPushDeviceIDStore: EYZFlowPushDeviceIDStore {
    private var id: String?

    public init(_ id: String? = nil) {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public func read() -> String {
        if let id { return id }
        let created = newUUIDv4()
        id = created
        return created
    }
}

/// The device id in `UserDefaults` under `eyzflow.deviceId`: the key and store
/// the EYZFlow iOS player (`UserDefaultsDeviceIDStore` in EYZFlowPlayer) uses,
/// and the web and Flutter players' storage key. An app with both the player
/// and push sends one id. The names differ from the player's so an app can
/// import both modules.
public final class UserDefaultsPushDeviceIDStore: EYZFlowPushDeviceIDStore, @unchecked Sendable {
    public static let defaultKey = "eyzflow.deviceId"

    public let key: String
    public let suiteName: String?
    private let lock = NSLock()

    /// `suiteName` nil is `UserDefaults.standard`, as the player uses it.
    public init(key: String = UserDefaultsPushDeviceIDStore.defaultKey, suiteName: String? = nil) {
        self.key = key
        self.suiteName = suiteName
    }

    public func read() -> String {
        lock.lock()
        defer { lock.unlock() }
        let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        if let stored = defaults.string(forKey: key), !stored.isEmpty { return stored }
        let id = newUUIDv4()
        defaults.set(id, forKey: key)
        return id
    }
}

/// A random (version 4) UUID, lower case.
func newUUIDv4() -> String {
    var generator = SystemRandomNumberGenerator()
    return newUUIDv4(using: &generator)
}

/// A version 4 UUID from `generator`'s bytes.
func newUUIDv4<G: RandomNumberGenerator>(using generator: inout G) -> String {
    var bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    bytes[6] = (bytes[6] & 0x0f) | 0x40
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    func part(_ from: Int, _ to: Int) -> Substring {
        hex[hex.index(hex.startIndex, offsetBy: from)..<hex.index(hex.startIndex, offsetBy: to)]
    }
    return "\(part(0, 8))-\(part(8, 12))-\(part(12, 16))-\(part(16, 20))-\(part(20, 32))"
}
