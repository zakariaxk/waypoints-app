import PerformanceModel
import SwiftUI
import Testing
@testable import Core
@testable import RaceFeature

@MainActor
private func finishedRun(_ opponent: Opponent, spec: VehicleSpec, car: Car) -> RaceModel {
    let m = RaceModel(car: car, spec: spec, opponent: opponent, tree: .sportsman)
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

extension PreviewStore {
    var weeklyRunCount: Int { weeklyRuns.count }
    var raceResultCount: Int { raceResults.count }
}

@MainActor
@Suite(.serialized) struct RunTests {
    let mustang = PreviewSeed.cars[0]
    let spec = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)

    @Test func beatingTheTopOpenRungOpensTheNextOne() {
        let first = finishedRun(.house(Ladder.cars[0]), spec: spec, car: mustang)
        #expect(first.won)
        #expect(RunView.opened(after: first, was: 0) == 1)
        // An older rung beaten again opens nothing new.
        #expect(RunView.opened(after: first, was: 3) == 3)
        // The last rung has nothing after it.
        let last = Ladder.cars.count - 1
        let top = finishedRun(.house(Ladder.cars[last]), spec: VehicleSpec(hpCrank: 1500, torqueLbFt: 1300, weightLb: 2600,
                                                                           redline: 8000, cylinders: 8, layout: .v, crankPlane: .flat),
                              car: mustang)
        #expect(RunView.opened(after: top, was: last) == last)
        // A bench race or a loss is not a rung.
        let bench = finishedRun(.bench(BenchCar(label: "Civic", spec: spec, mods: [])), spec: spec, car: mustang)
        #expect(RunView.opened(after: bench, was: 2) == 2)
        let slow = finishedRun(.house(Ladder.cars[last]), spec: VehicleSpec(hpCrank: 90, torqueLbFt: 90, weightLb: 3000, redline: 6000,
                                                                            cylinders: 4, layout: .inline, crankPlane: .cross),
                               car: mustang)
        #expect(!slow.won)
        #expect(RunView.opened(after: slow, was: last) == last)
    }

    @Test func aFinishedRunSavesToTheBoardOrTheResults() async {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let run = finishedRun(.house(Ladder.cars[0]), spec: spec, car: mustang)
        let weeklyBefore = await store.weeklyRunCount
        let resultsBefore = await store.raceResultCount
        await RunView.save(run, weekly: true, env: env)
        #expect(await store.weeklyRunCount == weeklyBefore + 1)
        #expect(await store.raceResultCount == resultsBefore)
        await RunView.save(run, weekly: false, env: env)
        #expect(await store.raceResultCount == resultsBefore + 1)
        let saved = try? await env.progress.raceResults(for: mustang.id)
        #expect(saved?.contains { $0.etMs == Int(run.meResult.quarterET * 1000) } == true)

        // Signed out, nothing is saved and nothing throws.
        let out = PreviewStore(signedIn: false)
        await RunView.save(run, weekly: false, env: PreviewEnvironment.make(store: out, router: PreviewRouter()))
        #expect(await out.raceResultCount == 0)
    }

    @Test func jumpingTheTreeShowsTheRedLightSlipAndRunsAgain() async {
        let w = await render(RunView(env: PreviewEnvironment.make(), car: mustang, spec: spec, opponent: .house(Ladder.cars[0]),
                                     tree: .pro), for: 0.2)
        // Launching before green is a red light. (No dump in messages: the run screen's labels trip the console recorder.)
        var jumped = await tap("Launch", in: w)
        if !jumped { jumped = await perform("Shift", in: w) }
        #expect(jumped)
        #expect(await until { shows("Run again", in: w) })
        #expect(await tap("Run again", in: w))
        #expect(await until { !shows("Run again", in: w) })
        // Jump it again so the run's loop ends.
        _ = await tap("Launch", in: w)
    }

    @Test func pastRunsAndTheOpenLadderRender() async throws {
        let r = RaceResult(userID: PreviewSeed.me, carID: mustang.id, mods: [], reactionMs: 200, etMs: 12_340, trapMphX10: 1100,
                           sixtyFtMs: 1_900, inputLog: Data(), modelVersion: PerformanceModelVersion.current)
        let w = await render(PastRuns(past: [r]), for: 0.1)
        #expect(shows("12.340 s", in: w))
        UserDefaults.standard.set(Ladder.cars.count - 1, forKey: Ladder.openedKey)
        defer { UserDefaults.standard.removeObject(forKey: Ladder.openedKey) }
        await render(NavigationStack { Lobby(env: PreviewEnvironment.make(), carID: mustang.id) }, for: 0.5)
    }
}
