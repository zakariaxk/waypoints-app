import Core
import Foundation
import Synchronization
import SwiftUI
import Testing
import UIKit
@testable import SafetyKit

/// A `SafetyService` that fails `report`, `block`, or `acceptTerms` with a chosen error and
/// logs what was called.
final class ScriptedSafety: SafetyService {
    let reportError: WaypointsError?, blockError: WaypointsError?, termsError: WaypointsError?
    private let log = Mutex<[String]>([])
    var calls: [String] { log.withLock { $0 } }

    init(report: WaypointsError? = nil, block: WaypointsError? = nil, terms: WaypointsError? = nil) {
        reportError = report; blockError = block; termsError = terms
    }

    func report(_ target: ContentRef, reason: ContentReportReason, note: String?) async throws {
        log.withLock { $0.append("report \(target.id) \(reason.rawValue) \(note ?? "-")") }
        if let reportError { throw reportError }
    }
    func reportedTargets() async throws -> Set<ContentRef> { [] }
    func block(_ user: UserID) async throws {
        log.withLock { $0.append("block") }
        if let blockError { throw blockError }
    }
    func unblock(_ user: UserID) async throws {}
    func blockedUsers() async throws -> [Profile] { [] }
    func blockedChanges() async -> AsyncStream<Set<UserID>> { AsyncStream { $0.finish() } }
    func check(_ text: String) async -> TextCheck { .ok }
    func needsTermsAcceptance() async -> Bool { true }
    func acceptTerms() async throws {
        log.withLock { $0.append("terms") }
        if let termsError { throw termsError }
    }
}

/// Runs the main run loop; sync so async tests may call it.
@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: .now.addingTimeInterval(seconds)) }

@MainActor @discardableResult
private func render(_ view: some View) async -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    let host = UIHostingController(rootView: view.environment(\.colorScheme, .dark))
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    pump(0.2)
    await Task.yield()
    host.view.layoutIfNeeded()
    return window
}

@MainActor @Suite struct SafetyViewsTests {
    let target = ContentRef(kind: .post, id: "p1")
    let author = UserID(raw: UUID())

    @Test func reportSheetRendersWithAndWithoutBlocking() async {
        let safety = ScriptedSafety()
        let blocking = await render(ReportSheet(target: target, thing: "post", handle: "dana_gti", blockUser: author, safety: safety))
        #expect(blocking.rootViewController != nil)
        await render(ReportSheet(target: target, thing: "post", blockUser: author, safety: safety))  // no handle
        await render(ReportSheet(target: target, thing: "comment", safety: safety))
    }

    @Test func termsGateRenders() async {
        let window = await render(TermsGate(safety: ScriptedSafety()) {})
        #expect(window.rootViewController != nil)
    }

    @Test func submitReportsThenBlocks() async {
        let safety = ScriptedSafety()
        let r = await ReportSheet.submit(safety, target: target, reason: .harassment, note: "rude", block: author, alreadyReported: false)
        #expect(r.reported && r.error == nil)
        #expect(safety.calls == ["report p1 harassment rude", "block"])
    }

    @Test func emptyNoteIsNilAndNoBlockWithoutAUser() async {
        let safety = ScriptedSafety()
        let r = await ReportSheet.submit(safety, target: target, reason: .spam, note: "", block: nil, alreadyReported: false)
        #expect(r.reported && r.error == nil && safety.calls == ["report p1 spam -"])
    }

    @Test func aRetryAfterAFailedBlockDoesNotReportTwice() async {
        let failing = ScriptedSafety(block: .offline)
        let first = await ReportSheet.submit(failing, target: target, reason: .scam, note: "", block: author, alreadyReported: false)
        #expect(first.reported && first.error == "Couldn't send the report. Check your connection and try again.")
        let ok = ScriptedSafety()
        let retry = await ReportSheet.submit(ok, target: target, reason: .scam, note: "", block: author, alreadyReported: first.reported)
        #expect(retry.error == nil && ok.calls == ["block"])
    }

    @Test(arguments: [
        (WaypointsError.rateLimited, "You're doing that a lot. Try again in a few minutes."),
        (.suspended, "This account is suspended. Write to support@waypoints.app."),
        (.server("x"), "Couldn't send the report. Check your connection and try again."),
    ])
    func reportErrorsExplainThemselves(_ error: WaypointsError, _ message: String) async {
        let r = await ReportSheet.submit(ScriptedSafety(report: error), target: target, reason: .other, note: "",
                                         block: author, alreadyReported: false)
        #expect(!r.reported && r.error == message)
    }

    @Test func agreeRecordsOrExplains() async {
        let ok = ScriptedSafety()
        #expect(await TermsGate.agree(ok) == nil && ok.calls == ["terms"])
        #expect(await TermsGate.agree(ScriptedSafety(terms: .offline)) == "Couldn't save. Check your connection and try again.")
    }
}
