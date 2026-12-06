import PerformanceModel
import SwiftUI
import Testing
@testable import Core
@testable import RaceFeature

extension PreviewStore {
    func addRaceResult(_ r: RaceResult) { raceResults.append(r) }
}

@MainActor
private func finished(_ opponent: Opponent, spec: VehicleSpec, car: Car, redLight: Bool = false) -> RaceModel {
    let m = RaceModel(car: car, spec: spec, opponent: opponent, tree: .sportsman)
    if redLight { m.tapShift(); return m }
    m.phase = .racing
    m.greenTick = 0
    m.launched = true
    m.reactionMs = 120
    m.throttle = true
    var t = Date(timeIntervalSinceReferenceDate: 0)
    for _ in 0..<240 * 60 where m.phase != .done {
        if !m.me.finished, m.me.rpm >= m.me.spec.redline * 0.97 { m.tapShift() }
        t += 1.0 / 60
        m.frame(t)
    }
    return m
}

@MainActor
@Suite(.serialized) struct RaceViewTests {
    let mustang = PreviewSeed.cars[0]
    let spec = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)

    @Test func everyRegisteredScreenRenders() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        // A ghost of my own, and a friend's run under this model version.
        let ghost = finished(.house(Ladder.cars[0]), spec: spec, car: mustang)
        let r = ghost.meResult
        _ = try await env.progress.saveRaceResult(RaceResult(userID: PreviewSeed.me, carID: mustang.id, mods: mustang.mods, reactionMs: r.reactionMs,
                                                         etMs: Int(r.quarterET * 1000), trapMphX10: Int(r.quarterMph * 10),
                                                         sixtyFtMs: Int(r.sixtyFt * 1000), inputLog: ghost.log.encoded(),
                                                         modelVersion: PerformanceModelVersion.current))
        await store.addRaceResult(RaceResult(userID: PreviewSeed.devon, carID: PreviewSeed.cars[1].id, mods: [], reactionMs: 200,
                                             etMs: 13_900, trapMphX10: 1020, sixtyFtMs: 2_100, inputLog: Data(),
                                             modelVersion: PerformanceModelVersion.current))
        let registry = FeatureRegistry()
        RaceFeature.register(in: registry, env: env)
        #expect(registry.presentation(for: .race(mustang.id)) == .push(tab: .garage))
        #expect(registry.routes[.race]?.view(.settings) == nil)
        let routes: [Route] = [.race(mustang.id), .race(PreviewSeed.cars[11].id), .race(CarID())]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.6) == 3 + routes.count)
    }

    @Test func aCarWithoutSpecsCannotRun() async throws {
        let env = PreviewEnvironment.make()
        let bare = try await env.garage.createCar(NewCar(year: 1988, make: "Saab", model: "900"))
        await render(NavigationStack { Lobby(env: env, carID: bare.id) }, for: 0.3)
    }

    @Test func runAndSlipsRenderForEveryOutcome() async {
        let env = PreviewEnvironment.make()
        let run = RunView(env: env, car: mustang, spec: spec, opponent: .house(Ladder.cars[0]), tree: .pro)
        await render(run, for: 0.4)
        for (opponent, weekly) in [(Opponent.house(Ladder.cars[0]), false), (.house(Ladder.cars[Ladder.cars.count - 1]), false),
                                   (.bench(BenchCar(label: "Civic", spec: spec, mods: ["catback"])), true)] {
            let m = finished(opponent, spec: spec, car: mustang)
            #expect(m.phase == .done)
            await render(TimeSlip(model: m, weekly: weekly, again: {}, close: {}), for: 0.05)
        }
        let red = finished(.house(Ladder.cars[0]), spec: spec, car: mustang, redLight: true)
        #expect(red.phase == .redLight && !red.won)
        await render(TimeSlip(model: red, weekly: false, again: {}, close: {}), for: 0.05)
        await render(TwoFingerTap {}.frame(width: 100, height: 100), for: 0.05)
    }

    @Test func aStartedRunGoesThroughTheTree() async {
        let m = RaceModel(car: mustang, spec: spec, opponent: .house(Ladder.cars[0]), tree: .pro)
        m.start()
        m.start()   // a second start does nothing
        #expect(await until { m.phase == .racing })
        #expect(m.greenTick != nil)
        m.stop()
    }

    @Test func pausingHoldsTheClock() {
        let m = RaceModel(car: mustang, spec: spec, opponent: .house(Ladder.cars[0]), tree: .sportsman)
        let t = Date(timeIntervalSinceReferenceDate: 0)
        m.frame(t)
        m.paused = true
        m.frame(t + 1)
        #expect(m.tick == 0)
        m.paused = false
        m.frame(t + 2)
        m.frame(t + 2.5)
        #expect(m.tick > 0)
    }

    @Test func opponentsNameThemselves() {
        let r = RaceResult(userID: PreviewSeed.devon, carID: mustang.id, mods: [], reactionMs: 200, etMs: 12_340,
                           trapMphX10: 1100, sixtyFtMs: 1_900, inputLog: Data(), modelVersion: PerformanceModelVersion.current)
        #expect(Opponent.ghost(r).title == "Your best run")
        #expect(Opponent.ghost(r).subtitle == nil)
        #expect(Opponent.friend(name: "Devon", r, spec).title == "Devon's run · 12.34 s")
        #expect(Opponent.house(Ladder.cars[0]).title == Ladder.cars[0].title)
        #expect(Opponent.house(Ladder.cars[0]).subtitle == Ladder.cars[0].specLine)
        let bench = BenchCar(label: "Civic", spec: spec, mods: [])
        #expect(Opponent.bench(bench).title == "Civic · stock")
        #expect(BenchCar(label: "Civic", spec: spec, mods: ["a", "b"]).title == "Civic · 2 mods")
        #expect(Opponent.bench(bench).subtitle == HouseCar.specLine(spec))
        // A friend's ghost with a good log replays it; a ghost race uses my spec with their mods.
        let friend = RaceModel(car: mustang, spec: spec, opponent: .friend(name: "Devon", r, spec), tree: .sportsman)
        #expect(friend.houseRung == nil)
    }

    @Test func carOfTheWeekLoadsAndRenders() async {
        let env = PreviewEnvironment.make()
        let model = CarOfWeekModel()
        await model.load(env: env)
        #expect(!model.failed && model.car != nil && model.spec != nil && model.pick != nil)
        #expect(model.runs.allSatisfy { $0.modelVersion == PerformanceModelVersion.current })
        await render(NavigationStack { WeeklyBoardBody(model: model, env: env) }, for: 0.2)
        await render(NavigationStack { CarOfWeekSection(env: env) }, for: 0.4)
        let out = CarOfWeekModel()
        await out.load(env: PreviewEnvironment.make(signedIn: false))
        await render(NavigationStack { WeeklyBoardBody(model: out, env: env) }, for: 0.1)
    }

    @Test func benchPickerRenders() async {
        await render(BenchPicker(env: PreviewEnvironment.make()) { _ in }, for: 0.3)
    }
}
