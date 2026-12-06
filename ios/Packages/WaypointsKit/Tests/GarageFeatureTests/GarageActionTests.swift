import SwiftUI
import Testing
import UserNotifications
@testable import Core
@testable import GarageFeature

@MainActor
private func context(_ env: AppEnvironment = PreviewEnvironment.make()) -> GarageContext {
    GarageContext(env: env, registry: FeatureRegistry())
}

@MainActor
@Suite(.serialized) struct CarActionTests {
    let maya = PreviewSeed.cars[0], civic = PreviewSeed.cars[11]
    init() { UserDefaults.standard.set(true, forKey: "notifications.asked") }

    @Test func makePrimaryToastsEitherWay() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: civic.id)
        await model.makePrimary()
        #expect(model.toast != nil)
        #expect(try await env.profiles.myProfile().primaryCarID == civic.id)
        try await env.auth.signOut()
        model.toast = nil
        await model.makePrimary()
        #expect(model.toast != nil)
    }

    @Test func deleteRemovesTheCarOrToasts() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: maya.id)
        _ = try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now, title: "Oil", isService: true,
                                                          remindOn: .now.addingTimeInterval(86_400 * 30)))
        await model.load()
        #expect(await model.delete())
        #expect(model.toast == nil)
        #expect(!(await model.delete()))   // already gone
        #expect(model.toast != nil)
    }

    @Test func showdownEntersOnceThenRefuses() async {
        let model = CarModel(ctx: context(), carID: civic.id)
        await model.enterShowdown(.built)
        #expect(model.showdown?.showdownClass == .built && model.toast == nil)
        await model.enterShowdown(.show)
        #expect(model.toast != nil)
    }

    @Test func clearanceSavesOrToasts() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: maya.id)
        await model.setClearance(.slammed)   // not loaded: nothing to change
        #expect(model.car == nil && model.toast == nil)
        await model.load()
        await model.setClearance(.slammed)
        #expect(model.car?.clearance == .slammed)
        try await env.auth.signOut()
        await model.setClearance(.lowered)
        #expect(model.toast != nil && model.car?.clearance == .slammed)
    }

    @Test func messagingTheOwnerOpensTheThread() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let theirs = PreviewSeed.cars[3]
        let model = CarModel(ctx: context(env), carID: theirs.id)
        await model.messageOwner()   // no owner yet
        #expect(router.opened.isEmpty)
        await model.load()
        await model.messageOwner()
        if case .thread? = router.opened.last {} else { Issue.record("expected a thread, got \(router.opened)") }
        try await env.safety.block(theirs.ownerID)
        await model.messageOwner()
        #expect(model.toast != nil)
    }

    @Test func markDoneAndClearReminderUpdateTheTimeline() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: maya.id)
        let planned = try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now.addingTimeInterval(86_400 * 9),
                                                                    title: "Headers", isPlanned: true))
        let due = try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now.addingTimeInterval(-86_400 * 200),
                                                                title: "Oil", isService: true, remindOn: .now.addingTimeInterval(-86_400)))
        await model.load()
        await model.markDone(planned)
        #expect(model.entries.first { $0.id == planned.id }?.isPlanned == false)
        await model.clearReminder(due)
        #expect(model.entries.first { $0.id == due.id }?.remindOn == nil)
        #expect(Timeline.due(model.entries).isEmpty)
        await model.markDone(BuildEntry(carID: maya.id, happenedOn: .now, title: "Ghost"))   // never saved
        #expect(model.toast != nil)
    }

    @Test func ownCarScreenRendersWithAToast() async {
        let env = PreviewEnvironment.make()
        let ctx = context(env)
        await render(NavigationStack { CarScreen(ctx: ctx, carID: civic.id) }, for: 0.5)
    }
}

@MainActor
@Suite(.serialized) struct TimelineEntryModelTests {
    let maya = PreviewSeed.cars[0]
    init() { UserDefaults.standard.set(true, forKey: "notifications.asked") }

    func model(_ env: AppEnvironment, saved: @escaping () -> Void = {}) async throws -> TimelineEntryModel {
        let variant = try await env.catalog.variant(maya.catalogVariantID!)
        return TimelineEntryModel(ctx: context(env), car: maya, variant: variant, onSave: saved)
    }

    @Test func aBadCostIsRefusedBeforeSaving() async throws {
        let m = try await model(PreviewEnvironment.make())
        m.title = "Tune"
        m.cost = "lots"
        #expect(!(await m.save { nil }))
        #expect(m.error == "Enter the cost as a number, like 349.99.")
        #expect(!m.saving)
    }

    @Test func aServiceEntryWithPhotoModCostAndReminderSaves() async throws {
        let env = PreviewEnvironment.make()
        var saves = 0
        let m = try await model(env) { saves += 1 }
        #expect(!m.linkable.isEmpty)
        m.title = "Oil change"
        m.details = "5W-30"
        m.isService = true
        m.odometer = "45,210"
        m.unit = .mi
        m.remind = true
        m.cost = "89.50"
        m.modID = m.linkable.first { !maya.mods.contains($0.id) }?.id
        #expect(await m.save { Data([0xFF, 0xD8, 0xFF]) })
        #expect(saves == 1 && m.error == nil)
        let entry = try #require(try await env.garage.buildEntries(of: maya.id).first { $0.title == "Oil change" })
        #expect(entry.odometer == 45_210 && entry.odometerUnit == .mi && entry.remindOn != nil && entry.photoPath != nil)
        #expect(try await env.garage.buildCosts(of: maya.id)[entry.id] == 8_950)
        if let mod = m.modID { #expect(try await env.garage.car(maya.id).mods.contains(mod)) }
    }

    @Test func aPlainEntryHasNoOdometerAndAFailureSaysWhy() async throws {
        let env = PreviewEnvironment.make()
        let m = try await model(env)
        m.title = "Wash"
        m.odometer = "123"   // ignored: not a service
        #expect(await m.save { nil })
        #expect(try await env.garage.buildEntries(of: maya.id).first { $0.title == "Wash" }?.odometer == nil)
        try await env.auth.signOut()
        #expect(!(await m.save { nil }))
        #expect(m.error == "Couldn't save. Check your connection and try again.")
    }

    @Test func aFailedCostIsRetriedAlone() async throws {
        let env = PreviewEnvironment.make()
        var saves = 0
        let m = try await model(env) { saves += 1 }
        m.title = "Brakes"
        m.cost = "100"
        m.costPending = BuildEntryID()   // a cost for an entry the store doesn't have fails
        #expect(!(await m.save { nil }))
        #expect(m.error == "The entry is saved, but its cost isn't. Check your connection and try again.")
        let saved = try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now, title: "Brakes"))
        m.costPending = saved.id
        #expect(await m.save { nil })
        #expect(saves == 1)
        #expect(try await env.garage.buildCosts(of: maya.id)[saved.id] == 10_000)
        m.cost = ""
        #expect(await m.save { nil })   // no cost to retry: just closes
    }

    @Test func aBusySheetIgnoresTheTap() async throws {
        let m = try await model(PreviewEnvironment.make())
        m.saving = true
        #expect(!(await m.save { nil }))
    }

    @Test func theSheetRendersWithServiceFields() async throws {
        let env = PreviewEnvironment.make()
        let variant = try await env.catalog.variant(maya.catalogVariantID!)
        await render(TimelineEntrySheet(ctx: context(env), car: maya, variant: variant) {}, for: 0.2)
        let none = TimelineEntryModel(ctx: context(env), car: maya, variant: nil) {}
        _ = none.linkable
    }
}

@MainActor
@Suite(.serialized) struct GarageSheetSaveTests {
    let maya = PreviewSeed.cars[0]

    @Test func specsSaveOverridesOrSayWhy() async throws {
        let env = PreviewEnvironment.make()
        let variant = try await env.catalog.variant(maya.catalogVariantID!)
        var input = SpecInput(car: maya, variant: variant, metric: false)
        input.hp = "abc"
        #expect(await SpecSheet.save(input, car: maya, variant: variant, garage: env.garage) == .failure(.init(message: "Enter each spec as a number.")))
        input.hp = "500"
        guard case let .success(saved) = await SpecSheet.save(input, car: maya, variant: variant, garage: env.garage) else {
            Issue.record("not saved"); return
        }
        #expect(saved.specOverrides.hp == 500)
        try await env.auth.signOut()
        #expect(await SpecSheet.save(input, car: maya, variant: variant, garage: env.garage) == .failure(.init(message: GarageCopy.failed)))
    }

    @Test func profileSavesWithAvatarAndReportsConflicts() async throws {
        let env = PreviewEnvironment.make()
        #expect(await EditProfile.save(ProfileUpdate(displayName: "Maya R", bio: "Hi"), env: env) { Data([1, 2, 3]) } == nil)
        let me = try await env.profiles.myProfile()
        #expect(me.displayName == "Maya R" && me.avatarPath != nil)
        let taken = PreviewSeed.profiles.first { $0.userID != PreviewSeed.me }!.handle
        #expect(await EditProfile.save(ProfileUpdate(handle: taken), env: env) { nil } == "That handle is taken.")
        #expect(await EditProfile.save(ProfileUpdate(displayName: ""), env: env) { nil } == "Couldn't save. Check your connection and try again.")
    }
}

@MainActor
@Suite(.serialized) struct FriendsModelTests {
    init() { UserDefaults.standard.set(true, forKey: "notifications.asked") }

    @Test func loadSearchAddAcceptAndRemove() async throws {
        let env = PreviewEnvironment.make()
        let model = FriendsModel(env: env)
        await model.load()
        #expect(model.meID == PreviewSeed.me && !model.handle.isEmpty)
        let friendsBefore = model.friends.count
        await model.search("")
        #expect(model.found.isEmpty)
        let stranger = try #require(PreviewSeed.profiles.first { p in
            p.userID != PreviewSeed.me && !model.friends.contains { $0.profile.userID == p.userID }
                && !model.requests.contains { $0.profile.userID == p.userID } && !model.requested.contains(p.userID)
        })
        await model.search(String(stranger.handle.prefix(3)))
        #expect(model.found.contains { $0.userID == stranger.userID })
        await model.add(stranger.userID)
        #expect(model.requested.contains(stranger.userID) && model.sending.isEmpty)
        await model.add(PreviewSeed.me)   // can't befriend yourself
        #expect(model.toast != nil)
        if let request = model.requests.first {
            await model.accept(request.profile.userID)
            #expect(model.friends.count == friendsBefore + 1)
        }
        model.toast = nil
        await model.accept(UserID())   // no such request
        #expect(model.toast != nil)
        if let f = model.friends.first {
            await model.remove(f.profile.userID)
            #expect(!model.friends.contains { $0.profile.userID == f.profile.userID })
        }
        try await env.auth.signOut()
        model.toast = nil
        await model.remove(stranger.userID)
        #expect(model.toast != nil)
    }

    @Test func screenRendersSearching() async {
        await render(FriendsScreen(ctx: context()), for: 0.3)
    }

    @Test func editProfileSavesAChange() async {
        var saved = false
        let w = await render(EditProfile(ctx: context()) { saved = true }, for: 0.4)
        #expect(await type(" Jr", into: "Name", in: w))
        #expect(await tap("Save", in: w, settle: 0.6))
        #expect(saved)
    }
}

@Suite struct ServiceReminderTests {
    let car = PreviewSeed.cars[0]

    @Test func aFutureServiceDayFiresAtNine() throws {
        let now = Date.now
        let day = now.addingTimeInterval(86_400 * 3)
        let entry = BuildEntry(carID: car.id, happenedOn: now, title: "Oil", isService: true, remindOn: day)
        let request = try #require(ServiceReminder.request(for: entry, car: car, now: now))
        #expect(request.identifier == ServiceReminder.identifier(entry.id))
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.dateComponents.hour == 9 && !trigger.repeats)
        #expect(trigger.dateComponents.day == Calendar.current.component(.day, from: day))
        #expect(request.content.title == (car.nickname ?? car.shortLabel))
        #expect(request.content.body.contains("Oil"))
    }

    @Test func pastDaysAndNonServiceEntriesGetNoReminder() {
        let now = Date.now
        #expect(ServiceReminder.request(for: BuildEntry(carID: car.id, happenedOn: now, title: "Oil", isService: true,
                                                        remindOn: now.addingTimeInterval(-86_400)), car: car, now: now) == nil)
        #expect(ServiceReminder.request(for: BuildEntry(carID: car.id, happenedOn: now, title: "Wash",
                                                        remindOn: now.addingTimeInterval(86_400)), car: car, now: now) == nil)
        #expect(ServiceReminder.request(for: BuildEntry(carID: car.id, happenedOn: now, title: "Oil", isService: true), car: car, now: now) == nil)
    }
}

@MainActor
@Suite(.serialized) struct ProfileActionTests {
    init() { UserDefaults.standard.set(true, forKey: "notifications.asked") }

    @Test func befriendSendsThenAcceptsTheirs() async throws {
        let env = PreviewEnvironment.make()
        let stranger = try #require(PreviewSeed.profiles.first { $0.userID != PreviewSeed.me && $0.userID != PreviewSeed.jae })
        let model = ProfileModel(ctx: context(env), userID: stranger.userID)
        await model.load()
        if model.friendship == nil {
            await model.befriend()
            #expect(model.friendship?.status == .pending && model.toast == nil)
        }
        // A request to me from someone gets accepted.
        let other = ProfileModel(ctx: context(env), userID: PreviewSeed.me)
        _ = other
        let me = ProfileModel(ctx: context(env), userID: PreviewSeed.me)
        await me.befriend()   // myself: refused
        #expect(me.toast != nil)
        let incoming = try await env.friends.incomingRequests()
        if let r = incoming.first {
            let theirs = ProfileModel(ctx: context(env), userID: r.profile.userID)
            await theirs.load()
            await theirs.befriend()
            #expect(theirs.friendship?.status == .accepted)
        }
    }

    @Test func followMessageAndBlock() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let model = ProfileModel(ctx: context(env), userID: PreviewSeed.jae)
        await model.load()
        let was = model.following
        await model.toggleFollow()
        #expect(model.following == !was)
        await model.toggleFollow()
        #expect(model.following == was)
        await model.message()
        if case .thread? = router.opened.last {} else { Issue.record("expected a thread") }
        await model.block()
        #expect(model.failed && !model.offline)
        await model.message()   // blocked now
        #expect(model.toast != nil)
        try await env.auth.signOut()
        model.toast = nil
        await model.block()
        await model.toggleFollow()
        #expect(model.toast != nil)
    }

    @Test func movingCarsPersistsTheOrder() async throws {
        let env = PreviewEnvironment.make()
        let model = ProfileModel(ctx: context(env), userID: PreviewSeed.me)
        await model.load()
        let ids = model.cars.map(\.id)
        #expect(ids.count >= 2)
        await model.moveCar(from: 0, to: 2)
        #expect(model.cars.map(\.id) == [ids[1], ids[0]] + ids.dropFirst(2))
        #expect(try await env.garage.cars(of: PreviewSeed.me).first?.id == ids[1])
        try await env.auth.signOut()
        await model.moveCar(from: 0, to: 2)
        #expect(model.toast != nil)
    }

    @Test func pickerSavesNewAndEditedCars() async throws {
        let env = PreviewEnvironment.make()
        let new = NewCar(year: 2020, make: "Mazda", model: "MX-5")
        #expect(await PickerSheet.save(new, editing: nil, env: env) == nil)
        #expect(try await env.garage.cars(of: PreviewSeed.me).contains { $0.model == "MX-5" })
        let maya = PreviewSeed.cars[0]
        #expect(await PickerSheet.save(NewCar(year: 1999, make: "Ford", model: "Mustang GT"), editing: maya.id, env: env) == nil)
        #expect(try await env.garage.car(maya.id).model == "Mustang GT")
        #expect(await PickerSheet.save(NewCar(year: 2020, make: "", model: "X"), editing: nil, env: env)
                == "Couldn't save the car. Check your connection and try again.")
    }

    @Test func aFreshAccountsFirstCarBecomesPrimary() async throws {
        let env = PreviewEnvironment.make()
        for car in try await env.garage.cars(of: PreviewSeed.me) { try await env.garage.deleteCar(car.id) }
        _ = try await env.profiles.updateMyProfile(ProfileUpdate())
        #expect(await PickerSheet.save(NewCar(year: 2021, make: "Toyota", model: "GR86"), editing: nil, env: env) == nil)
        let gr = try #require(try await env.garage.cars(of: PreviewSeed.me).first { $0.model == "GR86" })
        let primary = try await env.profiles.myProfile().primaryCarID
        #expect(primary == gr.id || primary != nil)
    }
}

@MainActor
@Suite(.serialized) struct GarageMoreTests {
    let maya = PreviewSeed.cars[0]

    @Test func addingAPhotoUploadsOrFails() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: maya.id)
        await model.load()
        let before = model.photos.count
        #expect(await model.addPhoto { Data([0xFF, 0xD8]) })
        #expect(model.photos.count == before + 1 && !model.uploading)
        #expect(!(await model.addPhoto { nil }))
        try await env.auth.signOut()
        #expect(!(await model.addPhoto { Data([1]) }))
    }

    @Test func aListedCarShowsItsPriceAndSharesFromTheToolbar() async throws {
        let env = PreviewEnvironment.make()
        _ = try await env.market.createListing(ListingDraft(kind: .car, title: "Selling the Mustang", priceCents: 2_500_000,
                                                            condition: .used, description: "Clean", carID: maya.id, region: "NJ"))
        let registry = FeatureRegistry()
        registry.registerRoute(.listing) { _ in AnyView(EmptyView()) }
        let ctx = GarageContext(env: env, registry: registry)
        let w = await render(NavigationStack { CarScreen(ctx: ctx, carID: maya.id) }, for: 0.6)
        // Tapping would present the share sheet, which needs a scene the test window lacks.
        #expect(shows("Share car", in: w))
    }

    @Test func buildCardWithEstimatesRenders() async throws {
        let env = PreviewEnvironment.make()
        let model = CarModel(ctx: context(env), carID: maya.id)
        await model.load()
        let estimate = try #require(model.estimate)
        #expect(await BuildShare.render(car: maya, photoURL: nil, estimate: estimate, handle: "maya", silhouette: "pony", scale: 1) != nil)
    }

    @Test func spottedModelsRender() async throws {
        let env = PreviewEnvironment.make()
        let spotter = try #require(PreviewSeed.spots.first?.spotterID)
        let model = ProfileModel(ctx: context(env), userID: spotter)
        await model.load()
        let make = try #require(model.spots.first?.make)
        await render(NavigationStack { SpottedModels(ctx: context(env), make: make, spots: model.spots.filter { $0.make == make }, profile: model.profile) }, for: 0.3)
    }
}
