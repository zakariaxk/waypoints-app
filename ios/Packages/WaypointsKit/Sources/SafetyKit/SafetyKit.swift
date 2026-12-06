import Core
import Foundation

/// Report and block flows, text filter, terms gate (plan section 10.10).
public enum SafetyKit {
    /// Live `SafetyService` against Supabase PostgREST. With no anon key it falls back to the
    /// preview store so a fresh clone runs.
    public static func makeLive(config: AppConfig, auth: any AuthService, profiles: any ProfileRepository) -> any SafetyService {
        guard !config.supabaseAnonKey.isEmpty else { return PreviewStore.shared }
        return LiveSafetyService(config: config, auth: auth, profiles: profiles)
    }
}

/// Words that block a post outright. Kept short and specific: the filter catches slurs and
/// threats, not ordinary swearing (car people swear).
enum WordList {
    static let blocked: Set<String> = [
        "nigger", "nigga", "faggot", "fag", "retard", "kike", "spic", "chink", "tranny", "wetback", "kys",
    ]

    static func check(_ text: String) -> TextCheck {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter }.map(String.init)
        if words.contains(where: blocked.contains) { return .blocked(reason: "language") }
        // Spacing and punctuation do not hide it ("kill your self", "k.i.l.l yourself"), but the
        // run must start on a word, so "skill yourself" passes.
        if words.indices.contains(where: { words[$0...].prefix(12).joined().hasPrefix("killyourself") }) {
            return .blocked(reason: "language")
        }
        return .ok
    }
}

actor LiveSafetyService: SafetyService {
    private let rest: URL
    private let anonKey: String
    private let auth: any AuthService
    private let profiles: any ProfileRepository
    private let session: URLSession
    private var blocked: Set<UserID> = []
    private var reported: Set<ContentRef> = []
    private var loaded = false
    private var owner: UserID?
    /// Whose rows `blocked` and `reported` hold, once loaded.
    private var loadedFor: UserID?
    /// Bumped on every account switch; a request that started under an older generation
    /// returned the previous user's rows and must not land in the new user's state.
    private var generation = 0
    private var continuations: [UUID: AsyncStream<Set<UserID>>.Continuation] = [:]

    init(config: AppConfig, auth: any AuthService, profiles: any ProfileRepository,
         session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
        rest = config.supabaseURL.appending(path: "rest/v1")
        anonKey = config.supabaseAnonKey
        self.auth = auth
        self.profiles = profiles
        Task { [weak self] in
            for await session in await auth.sessions() { await self?.reload(for: session?.userID) }
        }
    }

    private func reload(for user: UserID?) async {
        guard user != owner else { return }
        owner = user
        // A call beat the session stream to loading this user: the state is already theirs.
        if loaded, user == loadedFor { publish(); return }
        generation += 1
        let mine = generation
        loaded = false
        loadedFor = nil
        blocked = []
        reported = []
        // Publish only real state: a failed load leaves blocked/reported empty, and
        // yielding that would unhide content the user asked not to see.
        let loadedOK = user == nil ? true : (try? await load()) != nil
        if loadedOK, mine == generation { publish() }
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                         prefer: String = "return=minimal,resolution=ignore-duplicates") async throws -> Data {
        var components = URLComponents(url: rest.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var req = URLRequest(url: components.url!)
        req.httpMethod = method
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(prefer, forHTTPHeaderField: "Prefer")
        req.httpBody = body
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw WaypointsError.offline
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        switch code {
        case 200..<300: return data
        case 401: throw WaypointsError.notSignedIn
        case 403: throw WaypointsError.forbidden
        case 423: throw WaypointsError.suspended
        case 429: throw WaypointsError.rateLimited
        default: throw WaypointsError.server(String(decoding: data, as: UTF8.self))
        }
    }

    private func me() async throws -> UserID {
        guard let s = await auth.currentSession() else { throw WaypointsError.notSignedIn }
        return s.userID
    }

    private func load() async throws {
        guard !loaded else { return }
        let started = generation
        let me = try await me()
        struct Row: Decodable { let blocked_id: UUID }
        let data = try await request("GET", "blocks", query: [
            .init(name: "select", value: "blocked_id"), .init(name: "blocker_id", value: "eq.\(me)"),
        ])
        // SAFE-3: own reports hide their targets for the reporter (`content_reports_read_own` RLS).
        struct Reported: Decodable { let target_kind: String; let target_id: String }
        let rdata = try await request("GET", "content_reports",
                                      query: [.init(name: "select", value: "target_kind,target_id")])
        let reportedRows = try JSONDecoder().decode([Reported].self, from: rdata)
        // The account switched mid-load: these rows are the previous user's. Load again.
        guard started == generation else { return try await load() }
        blocked = Set(try JSONDecoder().decode([Row].self, from: data).map { UserID(raw: $0.blocked_id) })
        reported = Set(reportedRows.compactMap { r in
            ContentKind(rawValue: r.target_kind).map { ContentRef(kind: $0, id: r.target_id) }
        })
        loadedFor = me
        loaded = true
    }

    private func publish() {
        for c in continuations.values { c.yield(blocked) }
    }

    func report(_ target: ContentRef, reason: ContentReportReason, note: String?) async throws {
        try await load()
        let started = generation
        let me = try await me()
        let body: [String: String?] = ["reporter_id": me.description, "target_kind": target.kind.rawValue,
                                       "target_id": target.id, "reason": reason.rawValue, "note": note]
        // content_reports grants the reporter SELECT of own rows only (L53), so ON CONFLICT
        // (ignore-duplicates) is still denied; a report is a new row every time.
        _ = try await request("POST", "content_reports", body: try JSONEncoder().encode(body), prefer: "return=minimal")
        if started == generation { reported.insert(target) }
    }

    func reportedTargets() async throws -> Set<ContentRef> {
        try await load()
        return reported
    }

    func block(_ user: UserID) async throws {
        try await load()
        let started = generation
        let me = try await me()
        let body = ["blocker_id": me.description, "blocked_id": user.description]
        // The `blocks_cleanup` trigger ends the friendship and follows both ways.
        _ = try await request("POST", "blocks", body: try JSONEncoder().encode(body))
        guard started == generation else { return }
        blocked.insert(user)
        publish()
    }

    func unblock(_ user: UserID) async throws {
        try await load()
        let started = generation
        let me = try await me()
        _ = try await request("DELETE", "blocks", query: [
            .init(name: "blocker_id", value: "eq.\(me)"), .init(name: "blocked_id", value: "eq.\(user)"),
        ])
        guard started == generation else { return }
        blocked.remove(user)
        publish()
    }

    func blockedUsers() async throws -> [Profile] {
        try await load()
        return try await profiles.profiles(Array(blocked)).sorted { $0.handle < $1.handle }
    }

    func blockedChanges() async -> AsyncStream<Set<UserID>> {
        let ok = (try? await load()) != nil
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Set<UserID>.self, bufferingPolicy: .bufferingNewest(1))
        if ok { continuation.yield(blocked) }
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        return stream
    }

    private func drop(_ id: UUID) { continuations[id] = nil }

    func check(_ text: String) async -> TextCheck { WordList.check(text) }

    func needsTermsAcceptance() async -> Bool {
        guard let profile = try? await profiles.myProfile() else { return true }
        return !profile.acceptedCurrentTerms
    }

    func acceptTerms() async throws { try await profiles.acceptTerms() }
}
