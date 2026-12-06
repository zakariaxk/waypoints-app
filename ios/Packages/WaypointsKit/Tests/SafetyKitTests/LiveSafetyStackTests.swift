import Core
import Foundation
import Synchronization
import Testing
@testable import SafetyKit

/// An `AuthService` whose signed-in user a test switches at will. `accessToken` is whatever
/// the current user's token is: a seed user's real JWT against the stack, or a stub label.
actor SwitchableAuth: AuthService {
    private var current: AuthSession?
    private var streams: [UUID: AsyncStream<AuthSession?>.Continuation] = [:]

    init(_ session: AuthSession? = nil) { current = session }

    func switchTo(_ session: AuthSession?) {
        current = session
        for c in streams.values { c.yield(session) }
    }

    func sessions() async -> AsyncStream<AuthSession?> {
        let (stream, c) = AsyncStream.makeStream(of: AuthSession?.self)
        c.yield(current)
        streams[UUID()] = c
        return stream
    }

    func currentSession() async -> AuthSession? { current }
    func accessToken() async throws -> String {
        guard let current else { throw WaypointsError.notSignedIn }
        return current.accessToken
    }
    func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession { throw WaypointsError.forbidden }
    func sendEmailCode(to email: String) async throws {}
    func verifyEmailCode(_ code: String, email: String) async throws -> AuthSession { throw WaypointsError.forbidden }
    func completeOnboarding() async throws {}
    func signOut() async throws { switchTo(nil) }
    func deleteAccount() async throws {}
}

func authSession(_ id: UserID, token: String) -> AuthSession {
    AuthSession(userID: id, email: nil, accessToken: token, expiresAt: .distantFuture, needsOnboarding: false)
}

/// Delays responses per request, so a test can hold one user's load in flight.
final class SlowStub: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (delay: Double, code: Int, body: String)
    static let handlers = Mutex<[String: Handler]>([:])

    static func session(host: String, _ handler: @escaping Handler) -> URLSession {
        handlers.withLock { $0[host] = handler }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [SlowStub.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let (delay, code, body) = Self.handlers.withLock { $0[url.host() ?? ""] }?(request) ?? (0, 404, "")
        let client = client
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

/// The latest value `stream` yields within `wait`. Consuming ends the stream, so each call
/// needs a fresh `blockedChanges()`.
func latest(_ stream: AsyncStream<Set<UserID>>, wait: Duration = .milliseconds(300)) async -> Set<UserID>? {
    let box = Mutex<Set<UserID>?>(nil)
    let task = Task { for await v in stream { box.withLock { $0 = v } } }
    try? await Task.sleep(for: wait)
    task.cancel()
    return box.withLock { $0 }
}

@Suite struct AccountSwitchTests {
    let a = UserID(raw: UUID()), b = UserID(raw: UUID()), x = UserID(raw: UUID())

    private func config(_ host: String) -> AppConfig {
        AppConfig(supabaseURL: URL(string: "https://\(host)")!, supabaseAnonKey: "anon",
                  gatewayURL: URL(string: "https://gw.test")!, appVersion: "1")
    }

    /// A's blocks arrive late; B signs in meanwhile. A's rows must never land in B's state.
    @Test func inFlightLoadOfThePreviousUserIsDiscarded() async throws {
        let blockedX = "[{\"blocked_id\":\"\(x.raw.uuidString)\"}]"
        let http = SlowStub.session(host: "switch.test") { r in
            let isA = r.value(forHTTPHeaderField: "Authorization") == "Bearer A"
            let blocks = r.url!.lastPathComponent == "blocks"
            return (isA ? 0.6 : 0, 200, isA && blocks ? blockedX : "[]")
        }
        let auth = SwitchableAuth(authSession(a, token: "A"))
        let s = LiveSafetyService(config: config("switch.test"), auth: auth, profiles: PreviewStore(), session: http)
        try await Task.sleep(for: .milliseconds(100))  // A's load is in flight
        await auth.switchTo(authSession(b, token: "B"))
        try await Task.sleep(for: .milliseconds(1500))  // A's response has landed by now
        #expect(await latest(await s.blockedChanges()) == [])
        #expect(try await s.reportedTargets().isEmpty)
    }

    @Test func switchingUsersReloadsAndPublishes() async throws {
        let http = SlowStub.session(host: "switch2.test") { r in
            let isA = r.value(forHTTPHeaderField: "Authorization") == "Bearer A"
            let path = r.url!.lastPathComponent
            if r.httpMethod != "GET" { return (0, 201, "") }
            if path == "blocks" { return (0, 200, isA ? "[{\"blocked_id\":\"\(UUID().uuidString)\"}]" : "[]") }
            return (0, 200, isA ? #"[{"target_kind":"post","target_id":"pa"}]"# : "[]")
        }
        let auth = SwitchableAuth(authSession(a, token: "A"))
        let s = LiveSafetyService(config: config("switch2.test"), auth: auth, profiles: PreviewStore(), session: http)
        #expect(await latest(await s.blockedChanges())?.count == 1)
        #expect(try await s.reportedTargets() == [ContentRef(kind: .post, id: "pa")])
        await auth.switchTo(authSession(b, token: "B"))
        #expect(await latest(await s.blockedChanges()) == [])
        #expect(try await s.reportedTargets().isEmpty)
        // Signed out: subscribers get an empty set; a new subscription has nothing to load.
        let before = await s.blockedChanges()
        await auth.switchTo(nil)
        #expect(await latest(before) == [])
        #expect(await latest(await s.blockedChanges()) == nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.block(x) }
        await #expect(throws: WaypointsError.notSignedIn) { try await s.report(.user(x), reason: .spam, note: nil) }
    }

    @Test func blockLandingAfterASwitchStaysOutOfTheNewUser() async throws {
        let http = SlowStub.session(host: "switch3.test") { r in
            let isA = r.value(forHTTPHeaderField: "Authorization") == "Bearer A"
            return (isA && r.httpMethod == "POST" ? 0.5 : 0, r.httpMethod == "POST" ? 201 : 200, "[]")
        }
        let auth = SwitchableAuth(authSession(a, token: "A"))
        let s = LiveSafetyService(config: config("switch3.test"), auth: auth, profiles: PreviewStore(), session: http)
        _ = try await s.reportedTargets()
        async let blocking: Void = s.block(x)
        async let reporting: Void = s.report(.user(x), reason: .spam, note: nil)
        try await Task.sleep(for: .milliseconds(100))
        await auth.switchTo(authSession(b, token: "B"))
        try await blocking
        try await reporting
        #expect(await latest(await s.blockedChanges()) == [])
        #expect(try await s.reportedTargets().isEmpty)
    }

    /// A report filed before the session stream's first reload must survive that reload.
    @Test func reportRightAfterLaunchSticks() async throws {
        let http = SlowStub.session(host: "launch.test") { r in
            (r.httpMethod == "GET" ? 0.2 : 0.3, r.httpMethod == "POST" ? 201 : 200, "[]")
        }
        let s = LiveSafetyService(config: config("launch.test"), auth: SwitchableAuth(authSession(a, token: "A")),
                                  profiles: PreviewStore(), session: http)
        try await s.report(ContentRef(kind: .comment, id: "c1"), reason: .spam, note: nil)
        try await Task.sleep(for: .milliseconds(600))
        #expect(try await s.reportedTargets() == [ContentRef(kind: .comment, id: "c1")])
    }

    @Test func offlineMapsToOffline() async {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 2
        let auth = SwitchableAuth(authSession(a, token: "A"))
        let s = LiveSafetyService(config: AppConfig(supabaseURL: URL(string: "http://127.0.0.1:9")!, supabaseAnonKey: "anon",
                                                    gatewayURL: URL(string: "https://gw.test")!, appVersion: "1"),
                                  auth: auth, profiles: PreviewStore(), session: URLSession(configuration: c))
        await #expect(throws: WaypointsError.offline) { try await s.report(.user(x), reason: .other, note: nil) }
    }

    @Test func makeLiveFallsBackWithoutAKey() {
        let store = PreviewStore()
        let keyless = AppConfig(supabaseURL: URL(string: "https://x.test")!, supabaseAnonKey: "",
                                gatewayURL: URL(string: "https://gw.test")!, appVersion: "1")
        #expect(SafetyKit.makeLive(config: keyless, auth: store, profiles: store) is PreviewStore)
        let keyed = AppConfig(supabaseURL: URL(string: "https://x.test")!, supabaseAnonKey: "anon",
                              gatewayURL: URL(string: "https://gw.test")!, appVersion: "1")
        #expect(SafetyKit.makeLive(config: keyed, auth: store, profiles: store) is LiveSafetyService)
    }

    @Test func termsGoThroughTheProfileRepository() async throws {
        let store = PreviewStore()
        let s = LiveSafetyService(config: config("terms.test"), auth: SwitchableAuth(), profiles: store,
                                  session: SlowStub.session(host: "terms.test") { _ in (0, 200, "[]") })
        let before = await s.needsTermsAcceptance()
        #expect(before == !(try await store.myProfile().acceptedCurrentTerms))
        try await s.acceptTerms()
        #expect(await !s.needsTermsAcceptance())
        // No profile at all (signed out): the gate shows.
        let signedOut = PreviewStore(signedIn: false)
        let gated = LiveSafetyService(config: config("terms.test"), auth: SwitchableAuth(), profiles: signedOut,
                                      session: SlowStub.session(host: "terms.test") { _ in (0, 200, "[]") })
        #expect(await gated.needsTermsAcceptance())
    }
}

/// The local Supabase stack (`make test-ios-live`): dana (02) and priya (03), who share no
/// friendship or follow in the seed, so the block trigger removes nothing.
@Suite(.serialized, .enabled(if: LiveStack.available)) struct LiveStackSafetyTests {
    static let dana = UserID(raw: UUID(uuidString: "a0000000-0000-4000-8000-000000000002")!)
    static let priya = UserID(raw: UUID(uuidString: "a0000000-0000-4000-8000-000000000003")!)

    @Test func blockUnblockReportAgainstRLS() async throws {
        let auth = SwitchableAuth(try await LiveStack.session(.dana))
        let s = LiveSafetyService(config: LiveStack.config, auth: auth, profiles: PreviewStore())
        try await s.unblock(Self.priya)  // clean slate after an aborted run
        #expect(await latest(await s.blockedChanges())?.contains(Self.priya) == false)
        try await s.block(Self.priya)
        try await s.block(Self.priya)  // duplicate ignored (resolution=ignore-duplicates)
        #expect(await latest(await s.blockedChanges())?.contains(Self.priya) == true)
        _ = try await s.blockedUsers()

        // A fresh service reads the block back from the server.
        let fresh = LiveSafetyService(config: LiveStack.config, auth: auth, profiles: PreviewStore())
        #expect(await latest(await fresh.blockedChanges())?.contains(Self.priya) == true)

        try await s.unblock(Self.priya)
        #expect(await latest(await s.blockedChanges())?.contains(Self.priya) == false)

        // RLS: blocking on someone else's behalf is refused.
        let token = try await auth.accessToken()
        var req = URLRequest(url: LiveStack.config.supabaseURL.appending(path: "rest/v1/blocks"))
        req.httpMethod = "POST"
        req.setValue(LiveStack.config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"blocker_id\":\"\(Self.priya)\",\"blocked_id\":\"\(Self.dana)\"}".utf8)
        let (_, response) = try await URLSession.shared.data(for: req)
        #expect([401, 403].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
    }

    @Test func reportHidesForTheReporterOnly() async throws {
        let reporter: LiveStack.Seed = Bool.random() ? .dana : .priya
        let other: LiveStack.Seed = reporter == .dana ? .priya : .dana
        let auth = SwitchableAuth(try await LiveStack.session(reporter))
        let s = LiveSafetyService(config: LiveStack.config, auth: auth, profiles: PreviewStore())
        let target = ContentRef(kind: .post, id: UUID().uuidString.lowercased())
        try await s.report(target, reason: .spam, note: "safetykit live test")
        #expect(try await s.reportedTargets().contains(target))
        let fresh = LiveSafetyService(config: LiveStack.config, auth: auth, profiles: PreviewStore())
        #expect(try await fresh.reportedTargets().contains(target))

        // Switching account drops the reporter's state and loads the other user's.
        await auth.switchTo(try await LiveStack.session(other))
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await !s.reportedTargets().contains(target))
    }

    @Test func expiredTokenIsNotSignedIn() async throws {
        let auth = SwitchableAuth(authSession(Self.dana, token: "not-a-jwt"))
        let s = LiveSafetyService(config: LiveStack.config, auth: auth, profiles: PreviewStore())
        await #expect(throws: WaypointsError.notSignedIn) { try await s.block(Self.priya) }
    }
}

enum LiveStack {
    static let env = ProcessInfo.processInfo.environment
    static let available = env["WAYPOINTS_TEST_SUPABASE_URL"] != nil && env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] != nil
    static var config: AppConfig {
        AppConfig(supabaseURL: URL(string: env["WAYPOINTS_TEST_SUPABASE_URL"] ?? "http://127.0.0.1:54321")!,
                  supabaseAnonKey: env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] ?? "",
                  gatewayURL: URL(string: "http://127.0.0.1:8080")!, appVersion: "test")
    }

    enum Seed: String { case dana = "dana.whitfield", priya = "priya.natarajan" }

    /// Password grant for a seed user (`waypoints-dev`).
    static func session(_ user: Seed) async throws -> AuthSession {
        var req = URLRequest(url: config.supabaseURL.appending(path: "auth/v1/token").appending(queryItems: [.init(name: "grant_type", value: "password")]))
        req.httpMethod = "POST"
        req.setValue(config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"email\":\"\(user.rawValue)@waypoints.test\",\"password\":\"waypoints-dev\"}".utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        struct Token: Decodable { let access_token: String; struct U: Decodable { let id: UUID }; let user: U }
        let t = try JSONDecoder().decode(Token.self, from: data)
        return authSession(UserID(raw: t.user.id), token: t.access_token)
    }
}
