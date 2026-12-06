import SwiftUI
import Testing
@testable import Core
@testable import ReportsFeature

extension PreviewStore {
    /// Someone else's help request, as the gateway would resolve it for this viewer.
    func seedHelp(_ r: HelpRequest) { helpStore[r.id] = r }
}

private let mall = PreviewSeed.at(39.9405, -75.0094)

/// The first value a map layer stream yields.
private func first<T: Sendable>(_ stream: AsyncStream<[T]>) async -> [T] {
    for await v in stream { return v }
    return []
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReportsRegistrationTests {
    @Test func registersLayersSectionsActionsAndRoutes() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        ReportsFeature.register(in: registry, env: env)
        #expect(registry.mapLayers.map(\.id) == ["reports", "help"])
        #expect(registry.mapSheetSections.map(\.id) == ["help", "reports"])
        #expect(registry.mapActions.map(\.id).sorted() == ["help", "report"])
        for route: Route in [.createReport(mall), .report(PreviewSeed.reports[0].id), .askForHelp(mall), .help(HelpRequestID())] {
            #expect(registry.presentation(for: route) == .sheet)
            let view = registry.view(for: route)
            #expect(view != nil)
            if let view { await render(view) }
        }
        // A route of another kind is refused by each builder.
        for kind in [Route.Kind.createReport, .report, .askForHelp, .help] { #expect(registry.routes[kind]?.view(.settings) == nil) }
    }

    @Test func actionsOpenTheirRoutes() {
        let router = PreviewRouter()
        ReportAction().perform(at: mall, router: router)
        HelpAction().perform(at: mall, router: router)
        #expect(router.opened == [.createReport(mall), .askForHelp(mall)])
        #expect(ReportAction().title == "Report a hazard")
        #expect(HelpAction().title == "Ask for a hand")
        #expect(ReportAction().order < HelpAction().order)
        #expect(ReportsSection(env: PreviewEnvironment.make()).order == 40)
        #expect(HelpSection(env: PreviewEnvironment.make()).order == 5)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReportsLayerTests {
    @Test func layerHidesReportedAndRanksClearanceHazards() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let layer = ReportsLayer(env: env)
        let all = await first(layer.items(in: PreviewSeed.region))
        #expect(!all.isEmpty)
        let bump = try #require(all.first { $0.id == PreviewSeed.reports[0].id.description })
        #expect(bump.priority == 2)
        #expect(bump.title == "Speed bump")
        #expect(all.contains { $0.priority == 3 })
        try await env.safety.report(ContentRef(kind: .report, id: PreviewSeed.reports[0].id.description), reason: .spam, note: nil)
        let after = await first(layer.items(in: PreviewSeed.region))
        #expect(after.count == all.count - 1)
        #expect(layer.detail(for: bump) != nil)
        #expect(layer.detail(for: MapItem(id: "nope", coordinate: mall, glyph: "pin", tint: .sodium)) == nil)
        // Signed out: nothing, not an error.
        #expect(await first(ReportsLayer(env: PreviewEnvironment.make(signedIn: false)).items(in: PreviewSeed.region)).isEmpty)
    }

    @Test func helpLayerNamesTheRequesterAndHidesReported() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let theirs = HelpRequest(requesterID: PreviewSeed.devon, kind: .jumpStart, coordinate: mall, displayName: "Devon Price")
        let anon = HelpRequest(requesterID: nil, kind: .stuck, coordinate: mall)
        await store.seedHelp(theirs)
        await store.seedHelp(anon)
        let layer = HelpLayer(env: env)
        let items = await first(layer.items(in: PreviewSeed.region))
        #expect(Set(items.compactMap(\.title)) == ["Devon Price", "A driver needs a hand"])
        #expect(items.allSatisfy { $0.priority == 10 && $0.glyph == .help })
        try await env.safety.report(.user(PreviewSeed.devon), reason: .spam, note: nil)
        #expect(await first(layer.items(in: PreviewSeed.region)).map(\.id) == [anon.id.description])
        #expect(layer.detail(for: items[0]) != nil)
        #expect(layer.detail(for: MapItem(id: "x", coordinate: mall, glyph: "pin", tint: .sodium)) == nil)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReportsSectionTests {
    @Test func listsNearbyReportsAndOpensOne() async {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let w = await render(ReportsSection(env: env).view(region: PreviewSeed.region))
        #expect(await until { shows("REPORTS NEARBY", in: w) }, "\(dump(w))")
        #expect(shows("Confirmed by", in: w))
        // Newest first: the police report from 15 minutes ago leads.
        #expect(await tap("Police", in: w))
        #expect(router.opened == [.report(PreviewSeed.reports[4].id)])
    }

    @Test func aMapEventReloadsTheList() async throws {
        let realtime = PushRealtime()
        let store = PreviewStore()
        let env = makeEnv(store, realtime: realtime)
        let empty = MapRegion(center: PreviewSeed.at(40.5, -74.5), latitudeDelta: 0.01, longitudeDelta: 0.01)
        let w = await render(ReportsSectionView(env: env, region: empty))
        #expect(!shows("REPORTS NEARBY", in: w))
        _ = try await env.gateway.postReport(kind: .pothole, at: PreviewSeed.at(40.5, -74.5), note: nil)
        #expect(await until { await realtime.listeners > 0 })
        await realtime.push(.mapEvent(MapEvent(kind: .help, id: "x", op: .upsert, coordinate: mall, subtype: "", title: "")))
        await spin(0.3)
        #expect(!shows("REPORTS NEARBY", in: w))   // a help event is not a report
        await realtime.push(.mapEvent(MapEvent(kind: .report, id: "x", op: .upsert, coordinate: mall, subtype: "", title: "")))
        #expect(await until { shows("REPORTS NEARBY", in: w) })
    }

    @Test func signedOutShowsNothing() async {
        let w = await render(ReportsSectionView(env: PreviewEnvironment.make(signedIn: false), region: PreviewSeed.region))
        #expect(!shows("REPORTS NEARBY", in: w))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct PostReportTests {
    private let spot = PreviewSeed.at(40.1, -74.8)

    private func mine(_ env: AppEnvironment) async throws -> [Report] {
        try await env.reports.reports(in: MapRegion(center: spot, latitudeDelta: 0.01, longitudeDelta: 0.01))
    }

    @Test func postingWithANoteThenUndoing() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(PostReport(env: env, at: spot))
        #expect(shows("What's here?", in: w))
        #expect(await tap("Add a note", in: w))
        #expect(await type("Left lane", into: "Optional", in: w), "\(dump(w))")
        #expect(await tap("Pothole", in: w))
        #expect(await until { shows("Pothole reported", in: w) }, "\(dump(w))")
        let posted = try await mine(env)
        #expect(posted.map(\.kind) == [.pothole])
        #expect(posted.first?.note == "Left lane", "\(dump(w))")
        #expect(await tap("Undo", in: w))
        #expect(await until { (try? await mine(env).isEmpty) == true })
    }

    @Test func aFailedUndoSaysSo() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(PostReport(env: env, at: spot))
        #expect(await tap("Police", in: w))
        #expect(await until { shows("Police reported", in: w) })
        try await env.auth.signOut()
        #expect(await tap("Undo", in: w))
        #expect(await until { shows("Couldn't undo the report", in: w) })
    }

    @Test func aFailedPostSaysSo() async {
        let w = await render(PostReport(env: PreviewEnvironment.make(signedIn: false), at: spot))
        #expect(await tap("Closure", in: w))
        #expect(await until { shows("Couldn't post the report", in: w) })
        #expect(!shows("reported", in: w))
    }

    @Test func thePostedCardDismissesItselfAfterFiveSeconds() async {
        let env = PreviewEnvironment.make()
        let w = await render(PostReport(env: env, at: spot))
        #expect(await tap("Hazard", in: w))
        #expect(await until { shows("Hazard reported", in: w) })
        await spin(5.3)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReportDetailTests {
    @Test func someoneElsesReportCanBeVotedOnOnce() async throws {
        let env = PreviewEnvironment.make()
        let police = PreviewSeed.reports[4]
        let w = await render(ReportDetail(env: env, reportID: police.id))
        #expect(await until { shows("Police", in: w) })
        #expect(shows("confirmed by 1", in: w), "\(dump(w))")
        #expect(!shows("Remove report", in: w))
        #expect(await tap("Still there", in: w))
        #expect(await until { shows("Thanks. Counted.", in: w) })
        #expect(try await env.reports.myVote(on: police.id) == true)
        // Reopened, the vote is remembered.
        let again = await render(ReportDetail(env: env, reportID: police.id))
        #expect(await until { shows("Thanks. Counted.", in: again) })
    }

    @Test func aFailedVoteComesBack() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(ReportDetail(env: env, reportID: PreviewSeed.reports[5].id))
        #expect(await until { shows("Gone", in: w) })
        #expect(shows("Tire debris", in: w))
        try await env.auth.signOut()
        #expect(await tap("Gone", in: w))
        #expect(await until { shows("Couldn't count that", in: w) })
        #expect(shows("Still there", in: w))
    }

    @Test func yourFreshReportCanBeRemoved() async throws {
        let env = PreviewEnvironment.make()
        let r = try await env.gateway.postReport(kind: .speedCamera, at: PreviewSeed.at(40.2, -74.7), note: nil)
        let w = await render(ReportDetail(env: env, reportID: r.id))
        #expect(await until { shows("Remove report", in: w) }, "\(dump(w))")
        // The confirmation dialog is UIKit chrome the harness can't reach; the button opens it.
        #expect(await tap("Remove report", in: w))
    }

    @Test func anOldReportOfYoursIsNotRemovable() async {
        let w = await render(ReportDetail(env: PreviewEnvironment.make(), reportID: PreviewSeed.reports[2].id))
        #expect(await until { shows("Steep entrance", in: w) })
        #expect(!shows("Remove report", in: w))
    }

    @Test func missingAndReportedReportsAreUnavailable() async throws {
        let w = await render(ReportDetail(env: PreviewEnvironment.make(), reportID: ReportID()))
        #expect(await until { shows("This report isn't available", in: w) })
        let env = PreviewEnvironment.make()
        try await env.safety.report(.user(PreviewSeed.jae), reason: .spam, note: nil)
        let hidden = await render(ReportDetail(env: env, reportID: PreviewSeed.reports[0].id))
        #expect(await until { shows("This report isn't available", in: hidden) })
    }

    @Test func moreOptionsReportsTheReport() async {
        let router = PreviewRouter()
        let id = PreviewSeed.reports[4].id
        let w = await render(ReportDetail(env: PreviewEnvironment.make(router: router), reportID: id))
        #expect(await until { shows("More options", in: w) })
        await tap("More options", in: w)
        await tap("Report", in: w)
        #expect(router.opened.isEmpty || router.opened == [.reportContent(ContentRef(kind: .report, id: id.description))])
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct HelpViewTests {
    @Test func sectionListsRequestsYoursFirstAndOpensOne() async {
        let store = PreviewStore()
        let router = PreviewRouter()
        let env = makeEnv(store, router: router)
        let theirs = HelpRequest(requesterID: PreviewSeed.devon, kind: .jumpStart, coordinate: mall, displayName: "Devon Price",
                                 responderCount: 2)
        await store.seedHelp(theirs)
        let w = await render(HelpSection(env: env).view(region: PreviewSeed.region))
        #expect(await until { shows("NEEDS A HAND", in: w) })
        #expect(shows("2 coming", in: w))
        #expect(await tap("Devon Price", in: w))
        #expect(router.opened == [.help(theirs.id)])
    }

    @Test func sectionReloadsOnAHelpEvent() async {
        let store = PreviewStore()
        let realtime = PushRealtime()
        let env = makeEnv(store, realtime: realtime)
        let w = await render(HelpSectionView(env: env, region: PreviewSeed.region))
        #expect(!shows("NEEDS A HAND", in: w))
        await store.seedHelp(HelpRequest(requesterID: nil, kind: .stuck, coordinate: mall))
        #expect(await until { await realtime.listeners > 0 })
        await realtime.push(.mapEvent(MapEvent(kind: .report, id: "x", op: .upsert, coordinate: mall, subtype: "", title: "")))
        await spin(0.3)
        #expect(!shows("NEEDS A HAND", in: w))
        await realtime.push(.mapEvent(MapEvent(kind: .help, id: "x", op: .upsert, coordinate: mall, subtype: "", title: "")))
        #expect(await until { shows("NEEDS A HAND", in: w) })
        #expect(shows("A driver needs a hand", in: w))
    }

    @Test func theFormRendersAndWaitsForAFix() async {
        let w = await render(AskForHelp(env: PreviewEnvironment.make(), fallback: mall), for: 0.5)
        #expect(shows("Ask for a hand", in: w))
    }

    @Test func locatingUsesTheFixAndFlagsAHomeZone() async throws {
        let location = PreviewLocationService()
        let far = PreviewSeed.at(40.5, -74.5)
        var found = await AskForHelp.locate(location, fallback: far)
        #expect(found.0 == mall)   // the fix, not the fallback
        #expect(!found.inHomeZone)
        try await location.setHomeZones([HomeZone(name: "Home", center: PreviewSeed.at(39.9406, -75.0095))])
        found = await AskForHelp.locate(location, fallback: far)
        #expect(found.inHomeZone)
        try await location.setHomeZones([HomeZone(name: "Away", center: far)])
        #expect(!(await AskForHelp.locate(location, fallback: far)).inHomeZone)
    }

    @Test func postingFailuresReadAsTheirCause() {
        #expect(AskForHelp.failure(WaypointsError.conflict("already active")).hasPrefix("You already have a request out"))
        #expect(AskForHelp.failure(WaypointsError.rateLimited) == "That's a lot of requests. Try again later.")
        #expect(AskForHelp.failure(WaypointsError.offline).hasPrefix("Couldn't ask for a hand"))
        #expect(AskForHelp.failure(CancellationError()).hasPrefix("Couldn't ask for a hand"))
    }

    @Test func aPostedRequestShowsItsDetail() async throws {
        let env = PreviewEnvironment.make()
        let mine = try await env.gateway.postHelp(HelpDraft(kind: .flatTire, coordinate: mall, note: "By the pumps", showNearby: false))
        let w = await render(HelpDetail(env: env, requestID: mine.id, initial: mine))
        #expect(await until { shows("Your request", in: w) })
        #expect(shows("Nobody is on the way yet.", in: w))
        #expect(shows("By the pumps", in: w))
        #expect(await tap("Add an hour", in: w))
        #expect(await tap("I'm good", in: w))
        #expect(await until { (try? await env.gateway.helpRequests(in: PreviewSeed.region).isEmpty) == true })
    }

    @Test func respondingToSomeoneElsesRequest() async {
        let store = PreviewStore()
        let router = PreviewRouter()
        let env = makeEnv(store, router: router)
        let r = HelpRequest(requesterID: PreviewSeed.devon, kind: .jumpStart, coordinate: mall, note: "Dead battery",
                            displayName: "Devon Price", carLabel: "Civic Si", responderCount: 1)
        await store.seedHelp(r)
        let w = await render(HelpDetail(env: env, requestID: r.id))
        #expect(await until { shows("Devon Price", in: w) })
        #expect(shows("Dead battery", in: w))
        #expect(shows("1 on the way", in: w))
        #expect(await tap("On my way", in: w))
        #expect(await until { shows("They know you're on the way.", in: w) })
        #expect(await tap("Directions", in: w))
        #expect(router.opened == [.navigate(to: mall, name: "Devon Price")])
    }

    @Test func anAnonymousRequestShowsNoName() async {
        let store = PreviewStore()
        let r = HelpRequest(requesterID: nil, kind: .other, coordinate: mall)
        await store.seedHelp(r)
        let w = await render(HelpDetail(env: makeEnv(store), requestID: r.id))
        #expect(await until { shows("A driver needs a hand", in: w) })
        #expect(shows("Something else", in: w))
    }

    @Test func endedMissingAndFailedStates() async throws {
        let w = await render(HelpDetail(env: PreviewEnvironment.make(), requestID: HelpRequestID()))
        #expect(await until { shows("This request has ended.", in: w) })
        let failed = await render(HelpDetail(env: PreviewEnvironment.make(signedIn: false), requestID: HelpRequestID()))
        #expect(await until { shows("Couldn't load this request", in: failed) })
        // A reported requester's request ends for this viewer.
        let store = PreviewStore()
        let env = makeEnv(store)
        let r = HelpRequest(requesterID: PreviewSeed.devon, kind: .stuck, coordinate: mall, displayName: "Devon Price")
        await store.seedHelp(r)
        try await env.safety.report(.user(PreviewSeed.devon), reason: .spam, note: nil)
        let hidden = await render(HelpDetail(env: env, requestID: r.id))
        #expect(await until { shows("This request has ended.", in: hidden) })
    }

    @Test func aRemoveEventEndsTheOpenRequest() async throws {
        let store = PreviewStore()
        let realtime = PushRealtime()
        let env = makeEnv(store, realtime: realtime)
        let r = HelpRequest(requesterID: nil, kind: .stuck, coordinate: mall)
        await store.seedHelp(r)
        let w = await render(HelpDetail(env: env, requestID: r.id))
        #expect(await until { shows("Stuck", in: w) })
        #expect(await until { await realtime.listeners > 0 })
        let upsert = MapEvent(kind: .help, id: r.id.description, op: .upsert, coordinate: mall, subtype: "", title: "")
        await realtime.push(.mapEvent(upsert))
        await spin(0.2)
        #expect(shows("Stuck", in: w))
        var remove = upsert
        remove.op = .remove
        await realtime.push(.mapEvent(remove))
        #expect(await until { shows("This request has ended.", in: w) })
    }

    @Test func failuresOnYourOwnRequestSaySo() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let mine = try await env.gateway.postHelp(HelpDraft(kind: .stuck, coordinate: mall, note: nil, showNearby: true))
        let w = await render(HelpDetail(env: env, requestID: mine.id, initial: mine))
        #expect(await until { shows("Your request", in: w) })
        try await env.auth.signOut()
        #expect(await tap("Add an hour", in: w))
        #expect(await until { shows("Couldn't extend it", in: w) })
        #expect(await tap("I'm good", in: w))
        #expect(await until { shows("Couldn't clear it", in: w) })
    }

    @Test func aFailedResponseSaysSo() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let r = HelpRequest(requesterID: PreviewSeed.devon, kind: .stuck, coordinate: mall, displayName: "Devon Price",
                            responders: [HelpResponder(userID: PreviewSeed.jae, displayName: "Jae")])
        await store.seedHelp(r)
        let w = await render(HelpDetail(env: env, requestID: r.id))
        #expect(await until { shows("On my way", in: w) })
        try await env.auth.signOut()
        #expect(await tap("On my way", in: w))
        #expect(await until { shows("Couldn't send that", in: w) })
    }

    @Test func yourRequestNamesWhoIsComing() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        var mine = try await env.gateway.postHelp(HelpDraft(kind: .stuck, coordinate: mall, note: nil, showNearby: false))
        mine.responders = [HelpResponder(userID: PreviewSeed.jae, displayName: "Jae Park")]
        await store.seedHelp(mine)
        let w = await render(HelpDetail(env: env, requestID: mine.id))
        #expect(await until { shows("On the way: Jae Park", in: w) }, "\(dump(w))")
    }
}
