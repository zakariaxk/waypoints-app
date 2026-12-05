import Core
import Foundation
import PerformanceModel
import Testing
@testable import RaceFeature

private let spec = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)
private let car = Car(ownerID: UserID(), year: 2019, make: "Ford", model: "Mustang", trim: "GT", mods: ["intake_cai_na", "catback"])

/// Steps `m` one 240 Hz tick at a time on a synthetic clock until `until` holds.
@MainActor
private func run(_ m: RaceModel, clock: inout Date, maxTicks: Int = 240 * 70, until: (RaceModel) -> Bool,
                 each: (RaceModel) -> Void = { _ in }) {
    var n = 0
    while !until(m), n < maxTicks {
        let before = m.tick
        each(m)
        clock += RaceModel.dt
        m.frame(clock)
        if m.tick == before { clock += RaceModel.dt / 4; m.frame(clock) }
        n += 1
    }
}

/// A recorded run: launch after 30 ticks, shift near redline, lift for 40 ticks in second gear.
@MainActor
private func recorded() -> RaceModel {
    let m = RaceModel(car: car, spec: spec, opponent: .house(Ladder.cars[0]), tree: .sportsman)
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    m.frame(clock)
    m.phase = .racing
    m.greenTick = 0
    m.setThrottle(true)
    run(m, clock: &clock, until: { $0.tick >= 30 })
    m.tapShift()
    var liftAt: Int?
    run(m, clock: &clock, until: { $0.phase == .done }) { m in
        if !m.me.finished, m.me.rpm >= m.me.spec.redline * 0.97 { m.tapShift() }
        // Past the 0.2 s manual shift, where the clutch already cuts drive.
        if m.me.gear == 1, liftAt == nil { liftAt = m.tick + 60 }
        if let l = liftAt, m.tick == l { m.setThrottle(false) }
        if let l = liftAt, m.tick == l + 40 { m.setThrottle(true) }
    }
    return m
}

@MainActor
@Suite struct ReplayTests {
    @Test func aRecordedRunReplaysToTheSameSlip() throws {
        let m = recorded()
        #expect(m.phase == .done)
        #expect(m.log.launchTick == 30 && m.log.shifts.count >= 3 && m.log.lifts.count == 1)
        let mine = m.meResult
        let result = RaceResult(userID: car.ownerID, carID: car.id, mods: car.mods, reactionMs: mine.reactionMs,
                                etMs: Int(mine.quarterET * 1000), trapMphX10: Int(mine.quarterMph * 10),
                                sixtyFtMs: Int(mine.sixtyFt * 1000), inputLog: m.log.encoded())

        let ghost = RaceModel(car: car, spec: spec, opponent: .ghost(result), tree: .sportsman)
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        ghost.frame(clock)
        ghost.phase = .racing
        ghost.greenTick = 0
        run(ghost, clock: &clock, until: { $0.them.finished })
        let replay = ghost.themResult
        #expect(replay.reactionMs == mine.reactionMs)
        #expect(replay.sixtyFt == mine.sixtyFt)
        #expect(replay.eighthET == mine.eighthET)
        #expect(replay.quarterET == mine.quarterET)
        #expect(replay.quarterMph == mine.quarterMph)
    }

    @Test func liftingChangesTheRun() {
        // The replay must honour lifts: the same run without its lift is quicker.
        let m = recorded()
        var noLift = m.log
        noLift.lifts = []
        let r = RaceResult(userID: car.ownerID, carID: car.id, mods: car.mods, reactionMs: 0, etMs: 0, trapMphX10: 0,
                           sixtyFtMs: 0, inputLog: noLift.encoded())
        let ghost = RaceModel(car: car, spec: spec, opponent: .ghost(r), tree: .sportsman)
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        ghost.frame(clock)
        ghost.phase = .racing
        ghost.greenTick = 0
        run(ghost, clock: &clock, until: { $0.them.finished })
        #expect(ghost.themResult.quarterET < m.meResult.quarterET)
    }

    @Test func aMalformedLogRacesTheFallbackDriver() {
        let r = RaceResult(userID: car.ownerID, carID: car.id, mods: [], reactionMs: 0, etMs: 0, trapMphX10: 0,
                           sixtyFtMs: 0, inputLog: Data("not json".utf8))
        let ghost = RaceModel(car: car, spec: spec, opponent: .ghost(r), tree: .pro)
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        ghost.frame(clock)
        ghost.phase = .racing
        ghost.greenTick = 0
        run(ghost, clock: &clock, until: { $0.them.finished })
        #expect(ghost.them.finished)
        // Never a 0.000 reaction from replaying nothing.
        #expect(ghost.themResult.reactionMs >= 250)
    }

    @Test func leavingBeforeGreenIsARedLight() {
        let m = RaceModel(car: car, spec: spec, opponent: .house(Ladder.cars[0]), tree: .sportsman)
        m.phase = .tree(1)
        m.tapShift()
        #expect(m.phase == .redLight)
        #expect(!m.won)
    }
}

@Suite struct InputLogTests {
    @Test func roundTripsExactly() {
        let log = InputLog(launchRpm: 4123.456789012345, launchTick: 31, shifts: [400, 820, 1300], lifts: [[500, 520]])
        #expect(InputLog.decode(log.encoded()) == log)
        #expect(InputLog.decode(Data()) == nil)
    }

    @Test func fitsTheColumn() {
        let long = InputLog(launchRpm: 4000, launchTick: 30, shifts: Array(stride(from: 300, to: 3000, by: 300)),
                            lifts: (0..<20).map { [$0 * 100, $0 * 100 + 10] })
        #expect(long.encoded().count <= 4096)
    }

    @MainActor @Test func reactionInWholeMilliseconds() {
        #expect(RaceModel.ms(ticks: 0) == 0)
        #expect(RaceModel.ms(ticks: 24) == 100)
        #expect(RaceModel.ms(ticks: 29) == 120)
        #expect(RaceModel.ms(ticks: 240) == 1000)
    }
}

@Suite struct LadderTests {
    @Test func tenCarsEachQuickerThanTheLast() {
        #expect(Ladder.cars.count == 10)
        #expect(Ladder.cars.map(\.rung) == Array(0..<10))
        let ets = Ladder.cars.map { simulateRun(spec: $0.spec, mods: [], inputs: RunInputs()).quarterET }
        #expect(zip(ets, ets.dropFirst()).allSatisfy { $0 > $1 }, "\(ets)")
        // STR-9: about 16.5 s down to about 9 s.
        #expect((15.5...17.5).contains(ets[0]) && (8...10).contains(ets[9]), "\(ets)")
    }

    @Test func treeTiming() {
        // NHRA: Sportsman ambers 0.5 s apart, green 0.5 s after the last; Pro green 0.4 s after all three.
        #expect(TreeKind.sportsman.sequence.map(\.ms) == [1500, 500, 500, 500])
        #expect(TreeKind.sportsman.sequence.last?.lit == 4)
        #expect(TreeKind.pro.sequence.map(\.ms) == [1500, 400])
        #expect(TreeKind.pro.sequence.map(\.lit) == [3, 4])
    }

    @Test func specLineIsPlain() {
        let line = HouseCar.specLine(Ladder.cars[3].spec)
        #expect(line.contains("265 hp turbo") && line.contains("front-drive") && line.contains("manual"))
        #expect(HouseCar.specLine(Ladder.cars[0].spec).hasSuffix("front-drive automatic"))
    }
}
