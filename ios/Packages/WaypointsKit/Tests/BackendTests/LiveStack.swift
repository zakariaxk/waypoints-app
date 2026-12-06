import Core
import Foundation
import Supabase
import Synchronization
import Testing
@testable import Backend

/// The local Supabase stack (`make dev`), exposed by `make test-ios-live`. Suites that talk to
/// it are `.enabled(if: Live.available)` so plain `make test-ios` passes offline.
enum Live {
    static let env = ProcessInfo.processInfo.environment
    static let available = env["WAYPOINTS_TEST_SUPABASE_URL"] != nil && env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] != nil
    static let password = "waypoints-dev"

    static var config: AppConfig {
        AppConfig(supabaseURL: URL(string: env["WAYPOINTS_TEST_SUPABASE_URL"] ?? "http://127.0.0.1:54321")!,
                  supabaseAnonKey: env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] ?? "",
                  gatewayURL: URL(string: env["WAYPOINTS_TEST_GATEWAY_URL"] ?? "http://127.0.0.1:8080")!,
                  appVersion: "test")
    }

    /// Seed users (supabase/seed.sql): `a0000000-0000-4000-8000-0000000000NN`.
    enum Seed: Int, CaseIterable {
        case marcus = 1, dana, priya, tom, jaylen, sofia, ray, kenji, alexis, omar, bree, nick, deals

        var id: UserID { UserID(raw: UUID(uuidString: String(format: "a0000000-0000-4000-8000-%012d", rawValue))!) }
        var email: String {
            switch self {
            case .marcus: "marcus.reyes@waypoints.test"
            case .dana: "dana.whitfield@waypoints.test"
            case .priya: "priya.natarajan@waypoints.test"
            case .tom: "tom.kowalski@waypoints.test"
            case .jaylen: "jaylen.brooks@waypoints.test"
            case .sofia: "sofia.moretti@waypoints.test"
            case .ray: "ray.delgado@waypoints.test"
            case .kenji: "kenji.watanabe@waypoints.test"
            case .alexis: "alexis.grant@waypoints.test"
            case .omar: "omar.haddad@waypoints.test"
            case .bree: "bree.lawson@waypoints.test"
            case .nick: "nick.ferraro@waypoints.test"
            case .deals: "deals.wheels@waypoints.test"
            }
        }
    }

    /// A context with its own in-memory session store, unsigned.
    static func context() -> BackendContext { BackendContext(config: config, authStorage: MemoryAuthStorage()) }

    /// One signed-in context per seed user for the whole test process: GoTrue rate-limits
    /// password sign-ins per address, so every suite shares these.
    static func ctx(_ user: Seed) async throws -> BackendContext { try await Sessions.shared.ctx(user) }

    /// A unique, human-readable marker for rows a test creates.
    static func unique(_ prefix: String) -> String { "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())" }

    /// The `WaypointsError` a call threw, or nil.
    static func error(_ body: () async throws -> some Any) async -> WaypointsError? {
        do { _ = try await body(); return nil } catch { return error as? WaypointsError }
    }
}

private actor Sessions {
    static let shared = Sessions()
    private var made: [Live.Seed: Task<BackendContext, any Error>] = [:]

    func ctx(_ user: Live.Seed) async throws -> BackendContext {
        if let task = made[user] { return try await task.value }
        let task = Task {
            let ctx = Live.context()
            _ = try await ctx.client.auth.signIn(email: user.email, password: Live.password)
            return ctx
        }
        made[user] = task
        return try await task.value
    }
}

/// Session storage for tests: the keychain is unavailable to a bare xctest bundle, and each
/// client needs its own store so parallel users never share a session.
final class MemoryAuthStorage: AuthLocalStorage {
    private let items = Mutex<[String: Data]>([:])
    func store(key: String, value: Data) throws { items.withLock { $0[key] = value } }
    func retrieve(key: String) throws -> Data? { items.withLock { $0[key] } }
    func remove(key: String) throws { _ = items.withLock { $0.removeValue(forKey: key) } }
}

/// The first value `stream` yields within `wait`, or nil.
func first<T: Sendable>(_ stream: AsyncStream<T>, wait: Duration = .seconds(3)) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { for await v in stream { return v }; return nil }
        group.addTask { try? await Task.sleep(for: wait); return nil }
        let v = await group.next() ?? nil
        group.cancelAll()
        return v
    }
}

/// A 1x1 PNG.
let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
