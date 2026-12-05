import Core
import Foundation
import Supabase
import Testing
@testable import Backend

@Suite struct ErrorMappingTests {
    private func mapped(_ error: any Error) -> WaypointsError? { BackendContext.map(error) as? WaypointsError }

    @Test func waypointsErrorPassesThrough() {
        #expect(mapped(WaypointsError.conflict("handle")) == .conflict("handle"))
        #expect(mapped(WaypointsError.suspended) == .suspended)
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                      .cannotFindHost, .dataNotAllowed, .internationalRoamingOff])
    func connectivityIsOffline(_ code: URLError.Code) {
        #expect(mapped(URLError(code)) == .offline)
    }

    @Test func otherURLErrorIsServer() {
        guard case .server = mapped(URLError(.badServerResponse)) else { Issue.record("expected server"); return }
    }

    @Test(arguments: [
        ("23505", WaypointsError.conflict("m")),
        ("23514", .invalid("m")),           // check_violation, incl. the word filter and age gate
        ("23502", .invalid("m")),
        ("22001", .invalid("m")),
        ("22P02", .invalid("m")),
        ("23503", .invalid("m")),
        ("22023", .invalid("m")),
        ("PT429", .rateLimited),            // abuse_limit
        ("PT423", .suspended),              // suspended_write_guard
        ("42501", .forbidden),              // RLS / insufficient_privilege
        ("PGRST116", .notFound),            // .single() with zero rows
        ("P0002", .notFound),               // no_data_found
        ("PGRST301", .notSignedIn),
        ("PGRST302", .notSignedIn),
        ("PGRST303", .notSignedIn),
        ("XX000", .server("m")),
    ])
    func postgrestCodes(_ code: String, _ expected: WaypointsError) {
        #expect(mapped(PostgrestError(code: code, message: "m")) == expected)
    }

    @Test func postgrestWithoutCodeIsServer() {
        #expect(mapped(PostgrestError(message: "boom")) == .server("boom"))
    }

    @Test func wordFilterMessageSurvives() {
        let error = PostgrestError(code: "23514", message: "blocked language")
        #expect(mapped(error) == .invalid("blocked language"))
    }

    @Test func authSessionMissing() {
        #expect(mapped(AuthError.sessionMissing) == .notSignedIn)
    }

    private func api(_ status: Int, _ code: ErrorCode) -> AuthError {
        let response = HTTPURLResponse(url: URL(string: "http://127.0.0.1:54321")!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        return .api(message: "msg", errorCode: code, underlyingData: Data(), underlyingResponse: response)
    }

    @Test func authAPIErrors() {
        #expect(mapped(api(429, ErrorCode("anything"))) == .rateLimited)
        #expect(mapped(api(400, .overEmailSendRateLimit)) == .rateLimited)
        #expect(mapped(api(400, .overRequestRateLimit)) == .rateLimited)
        for code in [ErrorCode.sessionNotFound, .sessionExpired, .refreshTokenNotFound, .refreshTokenAlreadyUsed, .userNotFound] {
            #expect(mapped(api(400, code)) == .notSignedIn)
        }
        #expect(mapped(api(400, .otpExpired)) == .invalid("code"))
        #expect(mapped(api(422, .validationFailed)) == .invalid("code"))
        #expect(mapped(api(403, ErrorCode("x"))) == .invalid("code"))
        #expect(mapped(api(500, ErrorCode("unexpected_failure"))) == .server("msg"))
    }

    @Test func storageErrors() {
        #expect(mapped(StorageError(statusCode: "404", message: "nope")) == .notFound)
        #expect(mapped(StorageError(statusCode: "403", message: "nope")) == .forbidden)
        #expect(mapped(StorageError(statusCode: "500", message: "nope")) == .server("nope"))
        #expect(mapped(StorageError(message: "nope")) == .server("nope"))
    }

    @Test func decodingErrorIsServer() {
        struct Row: Decodable { let id: UUID }
        do {
            let _: Row = try decode(#"{"id":7}"#)
            Issue.record("decoded")
        } catch {
            guard case let .server(message) = mapped(error) else { Issue.record("expected server"); return }
            #expect(message.hasPrefix("Unexpected response"))
        }
    }

    @Test func unknownErrorIsServer() {
        struct Odd: Error {}
        guard case .server = mapped(Odd()) else { Issue.record("expected server"); return }
    }
}
