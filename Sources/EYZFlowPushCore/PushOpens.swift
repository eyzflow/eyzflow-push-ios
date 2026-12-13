import Foundation

/// What a notification open is reported for: a campaign, or a journey step.
public enum PushOpenRef: Hashable, Sendable, Codable {
    case campaign(String)
    case journey(String, stepId: String)

    /// The body of `POST .../push-opens`: `{ "campaign_id" }` or
    /// `{ "journey_id", "journey_step_id" }`, never both.
    public var jsonObject: [String: String] {
        switch self {
        case .campaign(let id): ["campaign_id": id]
        case .journey(let id, let stepId): ["journey_id": id, "journey_step_id": stepId]
        }
    }

    enum CodingKeys: String, CodingKey {
        case campaignId = "campaign_id"
        case journeyId = "journey_id"
        case journeyStepId = "journey_step_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .campaignId) {
            self = .campaign(id)
        } else {
            self = try .journey(
                c.decode(String.self, forKey: .journeyId),
                stepId: c.decode(String.self, forKey: .journeyStepId)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .campaign(let id):
            try c.encode(id, forKey: .campaignId)
        case .journey(let id, let stepId):
            try c.encode(id, forKey: .journeyId)
            try c.encode(stepId, forKey: .journeyStepId)
        }
    }
}

/// An open that was not sent yet: tapped while nobody was signed in, or
/// whose first send failed.
public struct PendingPushOpen: Equatable, Sendable, Codable {
    public var ref: PushOpenRef
    /// When the notification was tapped.
    public var openedAt: Date
    /// Sends that failed so far.
    public var failures: Int

    public init(ref: PushOpenRef, openedAt: Date, failures: Int = 0) {
        self.ref = ref
        self.openedAt = openedAt
        self.failures = failures
    }
}

/// Keeps opens that wait for a sign-in or a retry, across launches.
public protocol PendingPushOpenStore: Sendable {
    func load() async -> [PendingPushOpen]
    func save(_ opens: [PendingPushOpen]) async
}

/// In memory, for tests.
public actor MemoryPendingPushOpenStore: PendingPushOpenStore {
    private var opens: [PendingPushOpen]

    public init(_ opens: [PendingPushOpen] = []) {
        self.opens = opens
    }

    public func load() -> [PendingPushOpen] { opens }
    public func save(_ opens: [PendingPushOpen]) { self.opens = opens }
}

/// In `UserDefaults` under `eyzflow.push.pendingOpens.<storefrontId>`, as JSON.
public final class UserDefaultsPendingPushOpenStore: PendingPushOpenStore, @unchecked Sendable {
    public let key: String
    public let suiteName: String?
    private let lock = NSLock()

    public init(storefrontId: String, suiteName: String? = nil) {
        key = "eyzflow.push.pendingOpens.\(storefrontId)"
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    public func load() -> [PendingPushOpen] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PendingPushOpen].self, from: data)) ?? []
    }

    public func save(_ opens: [PendingPushOpen]) {
        lock.lock()
        defer { lock.unlock() }
        if opens.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(opens) {
            defaults.set(data, forKey: key)
        }
    }
}

/// Reports notification opens to the storefront (`POST .../push-opens`), so
/// campaigns and journeys get revenue credit for what viewers buy after a tap.
///
/// - Signed in: the open is sent at once.
/// - Signed out: the open waits, and is sent by `flush()` once a viewer is
///   signed in. It is dropped 24 hours after the tap.
/// - A failed send is tried once more on a later `flush()`, then dropped.
///
/// It never throws: reporting an open must not get in the way of the tap.
public actor PushOpenReporter {
    /// How long an open may wait for a sign-in.
    public static let maxAge: TimeInterval = 24 * 60 * 60
    /// Sends per open: the first and one retry.
    public static let maxAttempts = 2
    /// Opens kept at most; the oldest go first.
    public static let maxPending = 50

    public let api: EYZFlowPushAPI
    private let accessToken: AccessTokenProvider
    private let deviceIds: EYZFlowPushDeviceIDStore
    private let store: PendingPushOpenStore
    private let now: @Sendable () -> Date
    private var flushing = false
    private var flushAgain = false

    public init(
        api: EYZFlowPushAPI,
        accessToken: @escaping AccessTokenProvider,
        deviceIds: EYZFlowPushDeviceIDStore = UserDefaultsPushDeviceIDStore(),
        store: PendingPushOpenStore? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.accessToken = accessToken
        self.deviceIds = deviceIds
        self.store = store ?? UserDefaultsPendingPushOpenStore(storefrontId: api.storefrontId)
        self.now = now
    }

    /// The viewer tapped a notification: send its open now when someone is
    /// signed in, else keep it for `flush()`. A message without a campaign or
    /// a whole journey reference sends nothing.
    public func opened(_ message: EYZFlowPushMessage) async {
        guard let ref = message.openRef else { return }
        await opened(ref)
    }

    /// As `opened(_:)`, for a reference the app read itself.
    public func opened(_ ref: PushOpenRef) async {
        var opens = await store.load()
        opens.removeAll { $0.ref == ref }
        opens.append(PendingPushOpen(ref: ref, openedAt: now()))
        if opens.count > Self.maxPending { opens.removeFirst(opens.count - Self.maxPending) }
        await store.save(opens)
        await flush()
    }

    /// Sends the opens that wait, when a viewer is signed in. Call it after
    /// a sign-in; the library also calls it at launch and when the app
    /// becomes active. Opens older than 24 hours are dropped unsent.
    public func flush() async {
        // One flush at a time, so an open is never sent twice at once. A call
        // during a flush makes it look again for opens tapped meanwhile.
        guard !flushing else {
            flushAgain = true
            return
        }
        flushing = true
        defer { flushing = false }

        var tried: [PendingPushOpen] = []
        repeat {
            flushAgain = false
            let cutoff = now().addingTimeInterval(-Self.maxAge)
            let waiting = await store.load()
            let fresh = waiting.filter { $0.openedAt > cutoff }
            if fresh.count != waiting.count { await store.save(fresh) }
            // A failed open waits for a later flush, not this one.
            let due = fresh.filter { open in !tried.contains { $0.ref == open.ref && $0.openedAt == open.openedAt } }
            guard !due.isEmpty, let (bearer, device) = await credentials() else { return }

            for open in due {
                tried.append(open)
                let sent: Bool
                do {
                    try await api.reportOpen(open.ref, accessToken: bearer, deviceId: device)
                    sent = true
                } catch {
                    sent = false
                }
                // Opens tapped while this one was sending stay as they are.
                var opens = await store.load()
                guard let index = opens.firstIndex(where: { $0.ref == open.ref && $0.openedAt == open.openedAt }) else { continue }
                if sent || open.failures + 1 >= Self.maxAttempts {
                    opens.remove(at: index)
                } else {
                    opens[index].failures += 1
                }
                await store.save(opens)
            }
        } while flushAgain
    }

    /// The opens that wait.
    public func pending() async -> [PendingPushOpen] {
        await store.load()
    }

    private func credentials() async -> (String, String)? {
        guard let bearer = await accessToken()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bearer.isEmpty
        else { return nil }
        return (bearer, await deviceIds.read())
    }
}
