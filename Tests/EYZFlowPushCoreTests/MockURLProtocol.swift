import Foundation
@testable import EYZFlowPushCore

/// A request as the mock saw it, body read from the stream URLProtocol gets.
struct Sent: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?

    var path: String { url.path }
    var call: String { "\(method) \(path)" }
    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    var json: [String: Any]? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

struct Reply: Sendable {
    var status: Int
    var body: Data

    init(_ status: Int = 200, _ body: String = "") {
        self.status = status
        self.body = Data(body.utf8)
    }
}

/// Answers every request of its session from a handler and records them.
/// Each test makes its own `Mock`, keyed by a header, so tests can run in
/// parallel.
final class Mock: @unchecked Sendable {
    typealias Handler = @Sendable (Sent) -> Reply

    private static let lock = NSLock()
    private static var mocks: [String: Mock] = [:]

    let id = UUID().uuidString
    private let lock = NSLock()
    private var _requests: [Sent] = []
    private var _handler: Handler

    init(_ handler: @escaping Handler = { _ in Reply(200, #"{"registered":true,"marketing_opt_in":false}"#) }) {
        _handler = handler
        Mock.lock.withLock { Mock.mocks[id] = self }
    }

    deinit {
        let id = id
        Mock.lock.withLock { _ = Mock.mocks.removeValue(forKey: id) }
    }

    var handler: Handler {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requests: [Sent] { lock.withLock { _requests } }
    var calls: [String] { requests.map(\.call) }

    /// A session whose requests this mock answers.
    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpAdditionalHeaders = ["x-mock-id": id]
        return URLSession(configuration: configuration)
    }()

    func api(storefrontId: String = "sf-1", baseURL: String = "https://api.example.test") -> EYZFlowPushAPI {
        EYZFlowPushAPI(storefrontId: storefrontId, baseURL: URL(string: baseURL)!, session: session)
    }

    fileprivate static func find(_ id: String?) -> Mock? {
        guard let id else { return nil }
        return lock.withLock { mocks[id] }
    }

    fileprivate func answer(_ sent: Sent) -> Reply {
        let handler = lock.withLock {
            _requests.append(sent)
            return _handler
        }
        return handler(sent)
    }
}

final class MockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let mock = Mock.find(request.value(forHTTPHeaderField: "x-mock-id")), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        var headers = request.allHTTPHeaderFields ?? [:]
        headers.removeValue(forKey: "x-mock-id")
        let sent = Sent(method: request.httpMethod ?? "GET", url: url, headers: headers, body: Self.body(of: request))
        let reply = mock.answer(sent)
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "application/json",
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// Inside a URLProtocol `httpBody` is nil: the body comes as a stream.
    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// A token provider whose answer the test changes.
final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _token: String?
    private(set) var reads = 0

    init(_ token: String?) { _token = token }

    var token: String? {
        get { lock.withLock { _token } }
        set { lock.withLock { _token = newValue } }
    }

    var provider: AccessTokenProvider {
        { [self] in
            lock.withLock {
                reads += 1
                return _token
            }
        }
    }
}
