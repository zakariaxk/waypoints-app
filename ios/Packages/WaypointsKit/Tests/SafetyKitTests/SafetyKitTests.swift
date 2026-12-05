import Core
import Foundation
import Synchronization
import Testing
@testable import SafetyKit

@Suite struct WordListTests {
    @Test(arguments: ["you fag", "RETARD", "Nïgger", "kys", "kill yourself", "Kill your self!", "k.i.l.l yourself",
                      "go killyourself", "wetback.", "spic"])
    func blocks(_ text: String) {
        #expect(WordList.check(text) == .blocked(reason: "language"))
    }

    @Test(arguments: ["", "this car is fucking fast", "spicy tune", "fagioli", "skill yourself up", "build the skill yourself",
                      "skys clear", "kill switch", "retarded timing"])
    func allows(_ text: String) {
        #expect(WordList.check(text) == .ok)
    }
}

/// Answers requests per host, so parallel tests do not see each other's server.
final class StubServer: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (Int, String)
    static let handlers = Mutex<[String: Handler]>([:])
    static let log = Mutex<[String: [String]]>([:])

    static func session(host: String, _ handler: @escaping Handler) -> URLSession {
        handlers.withLock { $0[host] = handler }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubServer.self]
        return URLSession(configuration: c)
    }

    static func requests(_ host: String) -> [String] { log.withLock { $0[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!, host = url.host() ?? ""
        Self.log.withLock { $0[host, default: []].append("\(request.httpMethod ?? "") \(url.lastPathComponent)") }
        let (code, body) = Self.handlers.withLock { $0[host] }?(request) ?? (404, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct LiveSafetyServiceTests {
    let a = UserID(raw: UUID()), b = UserID(raw: UUID())

    /// Waits out the initial session reload so its publish cannot land between assertions.
    private func service(_ host: String, _ handler: @escaping StubServer.Handler) async -> LiveSafetyService {
        let config = AppConfig(supabaseURL: URL(string: "https://\(host)")!, supabaseAnonKey: "anon",
                               gatewayURL: URL(string: "https://gw.test")!, appVersion: "1")
        let store = PreviewStore()
        let s = LiveSafetyService(config: config, auth: store, profiles: store, session: StubServer.session(host: host, handler))
        try? await Task.sleep(for: .milliseconds(200))
        return s
    }

    private func blocksBody(_ ids: [UserID]) -> String {
        "[" + ids.map { "{\"blocked_id\":\"\($0.raw.uuidString)\"}" }.joined(separator: ",") + "]"
    }

    /// The first value the stream yields within `wait`, or nil.
    private func first(_ s: AsyncStream<Set<UserID>>, wait: Duration = .milliseconds(500)) async -> Set<UserID>? {
        await withTaskGroup(of: Set<UserID>?.self) { group in
            group.addTask { for await v in s { return v }; return nil }
            group.addTask { try? await Task.sleep(for: wait); return nil }
            let v = await group.next() ?? nil
            group.cancelAll()
            return v
        }
    }

    @Test func publishesTheLoadedBlockedSet() async throws {
        let body = blocksBody([a, b])
        let s = await service("load-ok.test") { r in
            r.url!.lastPathComponent == "blocks" ? (200, body)
                : (200, #"[{"target_kind":"post","target_id":"p1"},{"target_kind":"alien","target_id":"x"}]"#)
        }
        #expect(await first(await s.blockedChanges()) == [a, b])
        #expect(try await s.reportedTargets() == [ContentRef(kind: .post, id: "p1")])
    }

    @Test func failedLoadPublishesNothing() async throws {
        let s = await service("load-fail.test") { _ in (500, "down") }
        // Yielding an empty set here would unhide everything the user blocked.
        #expect(await first(await s.blockedChanges()) == nil)
        await #expect(throws: WaypointsError.self) { try await s.reportedTargets() }
        await #expect(throws: WaypointsError.self) { try await s.blockedUsers() }
    }

    @Test func blockAndUnblockPublishAndRelyOnTheTrigger() async throws {
        let host = "block.test"
        let s = await service(host) { r in r.httpMethod == "GET" && r.url!.lastPathComponent == "blocks" ? (200, "[]") : (200, "[]") }
        let stream = await s.blockedChanges()
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == [])
        try await s.block(a)
        #expect(await it.next() == [a])
        try await s.unblock(a)
        #expect(await it.next() == [])
        let log = StubServer.requests(host)
        #expect(log.contains("POST blocks") && log.contains("DELETE blocks"))
        // `blocks_cleanup` ends the friendship server-side; the client sends no second request.
        #expect(!log.contains { $0.hasSuffix("friendships") })
    }

    @Test func blockFailureDoesNotPublish() async throws {
        let s = await service("block-fail.test") { r in r.httpMethod == "POST" ? (403, "") : (200, "[]") }
        let stream = await s.blockedChanges()
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == [])
        await #expect(throws: WaypointsError.forbidden) { try await s.block(a) }
        #expect(await first(stream, wait: .milliseconds(200)) == nil)
    }

    @Test(arguments: [(401, WaypointsError.notSignedIn), (403, .forbidden), (423, .suspended), (429, .rateLimited),
                      (500, .server("boom"))])
    func statusCodesMapToErrors(_ code: Int, _ error: WaypointsError) async {
        let s = await service("status-\(code).test") { _ in (code, "boom") }
        await #expect(throws: error) { try await s.report(.user(b), reason: .spam, note: nil) }
    }

    @Test func reportHidesTheTargetForTheReporter() async throws {
        let s = await service("report.test") { r in
            r.httpMethod == "POST" ? (201, "") : r.url!.lastPathComponent == "blocks" ? (200, "[]") : (200, "[]")
        }
        _ = try await s.reportedTargets()
        try await s.report(ContentRef(kind: .comment, id: "c9"), reason: .harassment, note: "x")
        #expect(try await s.reportedTargets().contains(ContentRef(kind: .comment, id: "c9")))
    }

    @Test func textCheckUsesTheWordList() async {
        let s = await service("check.test") { _ in (200, "[]") }
        #expect(await s.check("kys") == .blocked(reason: "language"))
        #expect(await s.check("nice build") == .ok)
    }
}
