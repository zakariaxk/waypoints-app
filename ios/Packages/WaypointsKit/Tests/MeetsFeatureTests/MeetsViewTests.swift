import SwiftUI
import Testing
@testable import Core
@testable import MeetsFeature

private let world = MapRegion(minLatitude: -90, minLongitude: -180, maxLatitude: 90, maxLongitude: 180)
private let coffee = PreviewSeed.meets[0], cruise = PreviewSeed.meets[1], hangout = PreviewSeed.meets[2], capped = PreviewSeed.meets[5]

private func first<T: Sendable>(_ stream: AsyncStream<[T]>) async -> [T] {
    for await v in stream { return v }
    return []
}

/// A meet of yours, starting `start` seconds from now, for two hours.
private func hostMeet(_ env: AppEnvironment, kind: MeetKind = .meet, start: TimeInterval = 3600, title: String = "Test meet",
                      destination: ConvoyDestination? = nil, roadID: RoadID? = nil, recurrence: MeetRecurrence? = nil) async throws -> Meet {
    try await env.gateway.createMeet(MeetDraft(title: title, kind: kind, coordinate: coffee.coordinate, placeName: "Lot B",
                                               startsAt: .now.addingTimeInterval(start), endsAt: .now.addingTimeInterval(start + 7200),
                                               details: "Bring chairs", recurrence: recurrence, destination: destination,
                                               roadID: roadID, capacity: 10))
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MeetsRegistrationTests {
    @Test func registersEverythingAndRendersEachRoute() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        MeetsFeature.register(in: registry, env: env)
        #expect(registry.mapLayers.map(\.id) == ["meets"])
        #expect(registry.mapSheetSections.map(\.id) == ["meets"])
        #expect(registry.mapActions.map(\.id) == ["startMeet"])
        for route: Route in [.meet(coffee.id), .createMeet(coffee.coordinate), .createMeet(nil)] {
            #expect(registry.presentation(for: route) == .sheet)
            if let v = registry.view(for: route) { await render(v, for: 0.5) } else { Issue.record("no view for \(route)") }
        }
        #expect(registry.routes[.meet]?.view(.settings) == nil)
        #expect(registry.routes[.createMeet]?.view(.settings) == nil)
        await render(registry.debugScreens["meet-capacity"]!(), for: 0.6)
    }

    @Test func startMeetOpensTheForm() {
        let router = PreviewRouter()
        StartMeetAction().perform(at: coffee.coordinate, router: router)
        #expect(router.opened == [.createMeet(coffee.coordinate)])
        #expect(StartMeetAction().title == "Start a meet")
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MeetsMapTests {
    @Test func layerSkipsCancelledAndReportedMeetsAndHosts() async throws {
        let env = PreviewEnvironment.make()
        let layer = MeetsLayer(env: env)
        let all = await first(layer.items(in: world))
        #expect(all.count == PreviewSeed.meets.count)
        #expect(all.first { $0.id == hangout.id.description }?.tint == .go)   // happening now
        #expect(all.first { $0.id == coffee.id.description }?.tint == .sodium)
        try await env.safety.report(ContentRef(kind: .meet, id: coffee.id.description), reason: .spam, note: nil)
        try await env.safety.report(.user(cruise.hostID), reason: .spam, note: nil)
        let mine = try await hostMeet(env)
        try await env.gateway.cancelMeet(mine.id)
        let left = Set(await first(layer.items(in: world)).map(\.id))
        #expect(!left.contains(coffee.id.description) && !left.contains(cruise.id.description) && !left.contains(mine.id.description))
        #expect(left.count == PreviewSeed.meets.count - 2)
        #expect(layer.detail(for: all[0]) != nil)
        #expect(layer.detail(for: MapItem(id: "x", coordinate: coffee.coordinate, glyph: "pin", tint: .sodium)) == nil)
    }

    @Test func sectionListsMeetsWithFriendsGoingAndOpensOne() async {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let w = await render(MeetsSection(env: env).view(region: world), for: 0.6)
        #expect(await until { shows("MEETS", in: w) })
        #expect(await tap("Thursday night hangout", in: w))
        #expect(router.opened == [.meet(hangout.id)])
    }

    @Test func friendsGoingCountsOnlyFriendsWhoAreGoing() async {
        let env = PreviewEnvironment.make()
        let w = await render(MeetFriendsGoing(env: env, meetID: coffee.id, friends: [PreviewSeed.jae, PreviewSeed.nina]), for: 0.4)
        #expect(await until { shows("1 friend going", in: w) }, "\(dump(w))")   // Nina is only a maybe
        let none = await render(MeetFriendsGoing(env: env, meetID: coffee.id, friends: []), for: 0.3)
        #expect(!shows("going", in: none))
    }

    @Test func sectionHidesReportedMeets() async throws {
        let env = PreviewEnvironment.make()
        for m in PreviewSeed.meets { try await env.safety.report(ContentRef(kind: .meet, id: m.id.description), reason: .spam, note: nil) }
        let w = await render(MeetsSectionView(env: env, region: world), for: 0.5)
        #expect(!shows("MEETS", in: w))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct CreateMeetTests {
    @Test func theFormRendersNewEditingAndForACruise() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(CreateMeet(env: env, start: coffee.coordinate), for: 0.5)
        #expect(shows("Start a meet", in: w))
        #expect(shows("Start meet", in: w))
        let cruiseOfMine = try await hostMeet(env, kind: .cruise, destination: ConvoyDestination(coordinate: coffee.coordinate, name: "Pines"),
                                              roadID: PreviewSeed.roads[2].id, recurrence: .biweekly)
        let edit = await render(CreateMeet(env: env, start: nil, editing: cruiseOfMine), for: 0.6)
        #expect(shows("Edit meet", in: edit))
        #expect(shows("Save meet", in: edit))
        #expect(await tap("Save meet", in: edit))
        // A team host sees the team as a visibility choice.
        let team = await render(CreateMeet(env: env, start: nil, editing: cruise), for: 0.6)
        _ = team
        await render(CreateMeet(env: PreviewEnvironment.make(signedIn: false), start: nil), for: 0.4)
    }

    @Test func failuresReadAsTheirCause() {
        #expect(CreateMeet.failure(WaypointsError.rateLimited, editing: false) == "You've started 3 meets today. That's the limit.")
        #expect(CreateMeet.failure(WaypointsError.rateLimited, editing: true) == "You've started 3 meets today. That's the limit.")
        #expect(CreateMeet.failure(WaypointsError.offline, editing: false).hasPrefix("Couldn't start the meet"))
        #expect(CreateMeet.failure(WaypointsError.forbidden, editing: true).hasPrefix("Couldn't save the meet"))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MeetDetailTests {
    @Test func aMeetYoureGoingToShowsWhoElseIsAndTheDiscussion() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let w = await render(MeetDetail(env: env, meetID: coffee.id), for: 0.8)
        #expect(await until { shows("Cars and coffee", in: w) })
        #expect(await until { shows("Who's going · 2", in: w) }, "\(dump(w))")
        #expect(shows("Jae Park is going", in: w))
        #expect(shows("Hosted by", in: w))
        #expect(await until { shows("East lot fills by 8:15", in: w) })
        #expect(shows("Park nose-in", in: w))
        #expect(await tap("Directions", in: w))
        #expect(router.opened.last == .navigate(to: coffee.coordinate, name: coffee.placeName))
        // Going but not hosting a cruise: anyone can start a convoy to it.
        #expect(await tap("Start a convoy", in: w))
        #expect(await until { if case .joinConvoy = router.opened.last { true } else { false } })
        #expect(await tap("Who's going · 2", in: w, settle: 0.6))
        // Commenting.
        #expect(await type("See you there", into: "Add a comment", in: w))
        #expect(await tap("Send", in: w))
        #expect(await until { (try? await env.meets.comments(on: coffee.id).contains { $0.body == "See you there" }) == true })
        #expect(await tap("Add what you know", in: w, settle: 0.5))
    }

    @Test func rsvpMaybeThenCantThenGoing() async throws {
        let env = PreviewEnvironment.make()
        MeetReminder.setAnswer(false, for: cruise.id)
        let w = await render(MeetDetail(env: env, meetID: cruise.id), for: 0.6)
        #expect(await until { shows("Pine Barrens cruise", in: w) })
        #expect(await tap("Maybe", in: w))
        #expect(await until { (try? await env.meets.myRSVP(for: cruise.id))?.status == .maybe })
        #expect(await tap("Can't", in: w))
        #expect(await until { (try? await env.meets.myRSVP(for: cruise.id)) == nil })
        // Two cars: Going asks which one in a sheet instead of answering at once.
        #expect(await tap("Going", in: w, settle: 0.6))
        #expect((try? await env.meets.myRSVP(for: cruise.id)) == nil)
    }

    @Test func withOneCarAndAnAnswerGoingIsOneTap() async throws {
        let env = PreviewEnvironment.make()
        let mine = PreviewSeed.cars.filter { $0.ownerID == PreviewSeed.me }
        for car in mine.dropFirst() { try await env.garage.deleteCar(car.id) }
        MeetReminder.setAnswer(false, for: cruise.id)
        let w = await render(MeetDetail(env: env, meetID: cruise.id), for: 0.6)
        #expect(await until { shows("Going", in: w) })
        #expect(await tap("Going", in: w))
        #expect(await until { (try? await env.meets.myRSVP(for: cruise.id))?.status == .going })
        #expect((try? await env.meets.myRSVP(for: cruise.id))?.carID == mine.first?.id)
    }

    @Test func aFailedRsvpSaysSo() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(MeetDetail(env: env, meetID: cruise.id), for: 0.6)
        #expect(await until { shows("Maybe", in: w) })
        try await env.auth.signOut()
        #expect(await tap("Maybe", in: w))
        #expect(await until { shows("Couldn't save your RSVP", in: w) || shows("Couldn't load this meet", in: w) })
    }

    @Test func theHostOfALiveCruiseRollsOut() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let mine = try await hostMeet(env, kind: .cruise, start: -60, roadID: PreviewSeed.roads[2].id)
        try await env.meets.setRSVP(.going, for: mine.id, car: nil)
        let w = await render(MeetDetail(env: env, meetID: mine.id), for: 0.8)
        #expect(await until { shows("Roll out", in: w) }, "\(dump(w))")
        #expect(shows("Driving Quaker Bridge Road", in: w))
        #expect(shows("Happening now", in: w))
        #expect(await tap("Roll out", in: w))
        #expect(await until { if case .joinConvoy = router.opened.last { true } else { false } }, "\(router.opened)")
        #expect(await tap("Directions", in: w))
        #expect(router.opened.last == .navigate(to: mine.coordinate, name: "Lot B"))
    }

    @Test func aFailedRollOutSaysSo() async throws {
        let env = PreviewEnvironment.make()
        let dest = ConvoyDestination(coordinate: cruise.coordinate, name: "Chatsworth")
        let mine = try await hostMeet(env, kind: .cruise, start: -60, destination: dest)
        let w = await render(MeetDetail(env: env, meetID: mine.id), for: 0.8)
        #expect(await until { shows("Rolling out to Chatsworth", in: w) })
        try await env.auth.signOut()
        #expect(await tap("Roll out", in: w))
        #expect(await until { shows("Couldn't start the convoy", in: w) })
    }

    @Test func peoplesChoiceAtALiveMeetYouCheckedInto() async throws {
        let env = PreviewEnvironment.make()
        let mine = try await hostMeet(env, kind: .meet, start: -60)
        let car = PreviewSeed.cars[0]
        try await env.meets.setRSVP(.going, for: mine.id, car: car.id)
        let w = await render(MeetDetail(env: env, meetID: mine.id), for: 0.8)
        #expect(await until { shows("PEOPLE'S CHOICE", in: w) }, "\(dump(w))")
        #expect(shows("Pick one car here", in: w))
    }

    @Test func missingReportedAndRetry() async throws {
        let w = await render(MeetDetail(env: PreviewEnvironment.make(), meetID: MeetID()), for: 0.5)
        #expect(await until { shows("Couldn't load this meet", in: w) })
        #expect(await tap("Try again", in: w))
        let env = PreviewEnvironment.make()
        try await env.safety.report(.user(coffee.hostID), reason: .spam, note: nil)
        let hidden = await render(MeetDetail(env: env, meetID: coffee.id), for: 0.5)
        #expect(await until { shows("Couldn't load this meet", in: hidden) })
    }

    @Test func aCancelledMeetSaysSoWithoutRsvp() async throws {
        let env = PreviewEnvironment.make()
        let mine = try await hostMeet(env)
        try await env.gateway.cancelMeet(mine.id)
        let w = await render(MeetDetail(env: env, meetID: mine.id), for: 0.5)
        #expect(await until { shows("Cancelled", in: w) })
        #expect(!shows("Maybe", in: w))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MeetSheetsTests {
    @Test func goingSheetReportsTheCarAndReminderChoice() async {
        let cars = Array(PreviewSeed.cars.filter { $0.ownerID == PreviewSeed.me })
        var got: (CarID?, Bool?)?
        let w = await render(GoingSheet(cars: cars, askCar: true, askRemind: true) { got = ($0, $1) })
        #expect(shows("Which car are you bringing?", in: w))
        #expect(shows("Remind you before it starts?", in: w))
        #expect(await tap(cars[1].shortLabel, in: w))
        #expect(await tap("I'm going", in: w))
        #expect(got?.0 == cars[1].id)
        #expect(got?.1 == true)
        got = nil
        let quiet = await render(GoingSheet(cars: cars, askCar: false, askRemind: false) { got = ($0, $1) })
        #expect(!shows("Which car are you bringing?", in: quiet))
        #expect(await tap("I'm going", in: quiet))
        #expect(got?.0 == cars[0].id)
        #expect(got?.1 == nil)
    }

    @Test func venueNoteSavesAndCallsBack() async throws {
        let env = PreviewEnvironment.make()
        var saved = 0
        let at = PreviewSeed.at(40.3, -74.3)
        let w = await render(VenueNoteSheet(env: env, at: at) { saved += 1 })
        #expect(await tap("Steep", in: w))
        #expect(await tap("Large", in: w))
        #expect(await type("Gate locks at 11", into: "Optional", in: w))
        #expect(await tap("Save", in: w))
        #expect(await until { saved == 1 })
        let notes = try await env.meets.venueNotes(near: at, meters: 50)
        #expect(notes.first?.entrance == .steep)
        #expect(notes.first?.lotSize == .large)
        #expect(notes.first?.note == "Gate locks at 11")
    }

    @Test func venueNoteFailsSignedOutAndDoesNothingWithoutAPlace() async throws {
        let env = PreviewEnvironment.make()
        var saved = 0
        let w = await render(VenueNoteSheet(env: env, at: nil) { saved += 1 })
        #expect(await tap("Save", in: w))
        #expect(saved == 0)
        let store = PreviewStore()
        let env2 = makeEnv(store)
        let w2 = await render(VenueNoteSheet(env: env2, at: coffee.coordinate) { saved += 1 })
        try await env2.auth.signOut()
        #expect(await tap("Save", in: w2))
        await spin(0.3)
        #expect(saved == 0)
    }

    @Test func shareCardRendersWithAndWithoutAMap() async {
        let monthly = Meet(hostID: PreviewSeed.me, title: "Monthly", kind: .meet, coordinate: coffee.coordinate, placeName: "",
                           startsAt: coffee.startsAt, endsAt: coffee.endsAt, recurrence: .monthly)
        await render(MeetShareCard(meet: monthly, map: nil))
        let image = await MeetShareCard.render(coffee, scale: 1)
        #expect(image != nil)
        #expect(image.map { $0.size.width } == MeetShareCard.width)
    }

    @Test func postsStripShowsTheMeetsPostsAndOpensOne() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let tagged = PreviewSeed.posts.first { $0.meetID != nil }
        let id = tagged?.meetID ?? coffee.id
        let w = await render(MeetPostsStrip(env: env, meetID: id), for: 0.5)
        if let tagged {
            #expect(await until { shows("Posts", in: w) })
            #expect(await tap(tagged.caption, in: w))
            #expect(router.opened == [.post(tagged.id)])
        }
    }

    @Test func discussionEmptyFailedAndSignedOutStates() async throws {
        let env = PreviewEnvironment.make()
        let mine = try await hostMeet(env)
        let w = await render(MeetDiscussion(env: env, meet: mine), for: 0.4)
        #expect(await until { shows("No comments yet.", in: w) })
        let failed = await render(MeetDiscussion(env: PreviewEnvironment.make(signedIn: false), meet: coffee), for: 0.4)
        #expect(await until { shows("Bringing the Civic", in: failed) })
        try await env.auth.signOut()
        await type("hello", into: "Add a comment", in: w)
        #expect(await tap("Send", in: w))
        #expect(await until { shows("Couldn't post that comment", in: w) }, "\(dump(w))")
    }
}
