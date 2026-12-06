import Core
import Foundation

/// The local stack `make test-ios-live` exposes (Supabase, gateway). Suites that need it are
/// `.enabled(if: LiveStack.available)`, so plain `make test-ios` skips them.
enum LiveStack {
    static let env = ProcessInfo.processInfo.environment
    static let supabaseURL = env["WAYPOINTS_TEST_SUPABASE_URL"].flatMap(URL.init(string:))
    static let anonKey = env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] ?? ""
    static let gatewayURL = env["WAYPOINTS_TEST_GATEWAY_URL"].flatMap(URL.init(string:))
    static var available: Bool { supabaseURL != nil && !anonKey.isEmpty && gatewayURL != nil }

    static var config: AppConfig {
        AppConfig(supabaseURL: supabaseURL!, supabaseAnonKey: anonKey, gatewayURL: gatewayURL!, appVersion: "test")
    }

    /// Password sign-in for a seed account (supabase/seed.sql, password `waypoints-dev`).
    static func signIn(_ email: String) async throws -> AuthSession {
        var request = URLRequest(url: supabaseURL!.appending(path: "auth/v1/token").appending(queryItems: [.init(name: "grant_type", value: "password")]))
        request.httpMethod = "POST"
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": "waypoints-dev"])
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let token = try require(json["access_token"] as? String)
        let user = try require((json["user"] as? [String: Any])?["id"] as? String)
        return AuthSession(userID: UserID(string: user)!, email: email, accessToken: token,
                           expiresAt: .now.addingTimeInterval(3600), needsOnboarding: false)
    }

    /// A gateway JSON call as `session`; returns the status and body.
    @discardableResult
    static func gateway(_ method: String, _ path: String, as session: AuthSession, body: [String: Any?]? = nil) async throws
        -> (Int, Data) {
        var request = URLRequest(url: gatewayURL!.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}

private func require<T>(_ value: T?) throws -> T {
    guard let value else { throw URLError(.cannotParseResponse) }
    return value
}

/// An `AuthService` a test drives: emit a session, swap its token, sign out, or make
/// `accessToken()` fail.
actor TestAuth: AuthService {
    private var session: AuthSession?
    private var continuations: [UUID: AsyncStream<AuthSession?>.Continuation] = [:]
    var failToken = false

    init(_ session: AuthSession?) { self.session = session }

    func set(_ new: AuthSession?) {
        session = new
        for c in continuations.values { c.yield(new) }
    }

    func setFailToken(_ fail: Bool) { failToken = fail }

    func sessions() async -> AsyncStream<AuthSession?> {
        let (stream, continuation) = AsyncStream<AuthSession?>.makeStream()
        continuation.yield(session)
        continuations[UUID()] = continuation
        return stream
    }
    func currentSession() async -> AuthSession? { session }
    func accessToken() async throws -> String {
        guard !failToken, let session else { throw WaypointsError.notSignedIn }
        return session.accessToken
    }
    func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession { throw WaypointsError.forbidden }
    func sendEmailCode(to email: String) async throws {}
    func verifyEmailCode(_ code: String, email: String) async throws -> AuthSession { throw WaypointsError.forbidden }
    func completeOnboarding() async throws {}
    func signOut() async throws { set(nil) }
    func deleteAccount() async throws {}
}

/// Reads an `AsyncStream` from a background task so a test can wait for a matching value.
actor Collector<Value: Sendable> {
    private(set) var all: [Value] = []
    private var task: Task<Void, Never>?

    static func of(_ stream: AsyncStream<Value>) async -> Collector {
        let c = Collector()
        await c.start(stream)
        return c
    }

    private func start(_ stream: AsyncStream<Value>) {
        task = Task { for await v in stream { self.all.append(v) } }
    }

    func stop() { task?.cancel() }

    /// Waits up to `seconds` for a value matching `match`, returning the first one.
    /// Only values from index `after` on count, so a test can wait for what comes next.
    func first(after: Int = 0, within seconds: Double = 10, where match: @Sendable (Value) -> Bool) async -> Value? {
        let end = Date.now.addingTimeInterval(seconds)
        while true {
            if let v = all.dropFirst(after).first(where: match) { return v }
            guard Date.now < end else { return nil }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    var count: Int { all.count }
}
