import Foundation
import Testing
@testable import Core
@testable import ShowdownFeature

@Suite struct MovementTests {
    @Test func climbFromARankedPlaceShowsTheDelta() {
        #expect(Showdown.movement(before: 5, after: 2, in: .street) == "▲ 3 in Street")
        #expect(Showdown.movement(before: 1, after: 0, in: .classic) == "▲ 1 in Classic")
    }

    @Test func otherwiseItShowsTheRank() {
        #expect(Showdown.movement(before: nil, after: 0, in: .built) == "#1 in Built")   // newly ranked, not "▲ 100"
        #expect(Showdown.movement(before: 3, after: 3, in: .show) == "#4 in Show")
        #expect(Showdown.movement(before: 2, after: 4, in: .street) == "#5 in Street")
    }

    @Test func unrankedAfterShowsNothing() {
        #expect(Showdown.movement(before: 2, after: nil, in: .street) == nil)
        #expect(Showdown.movement(before: nil, after: nil, in: .street) == nil)
    }

    @Test func classesCycleAndHaveNames() {
        #expect(ShowdownClass.allCases.map(\.next) == [.built, .show, .classic, .street])
        #expect(ShowdownClass.allCases.map(\.name) == ["Street", "Built", "Show", "Classic"])
    }
}

@MainActor
@Suite struct PairTests {
    let env = PreviewEnvironment.make()

    func classWithPairs() async throws -> ShowdownClass {
        for c in ShowdownClass.allCases where try await env.showdown.nextPair(in: c) != nil { return c }
        throw CancellationError()
    }

    @Test func nextPairIsOneClassNeverYoursAndNeverHidden() async throws {
        let cls = try await classWithPairs()
        let pair = try #require(try await Showdown.nextPair(env: env, in: cls))
        #expect(pair.left.car.id != pair.right.car.id)
        #expect(pair.left.entry.showdownClass == cls && pair.right.entry.showdownClass == cls)
        #expect(pair.left.owner.userID != PreviewSeed.me && pair.right.owner.userID != PreviewSeed.me)
        #expect(abs(pair.left.entry.rating - pair.right.entry.rating) <= 150)
    }

    @Test func reportedCarsAndOwnersNeverAppear() async throws {
        let cls = try await classWithPairs()
        let pair = try #require(try await Showdown.nextPair(env: env, in: cls))
        try await env.safety.report(ContentRef(kind: .car, id: pair.left.car.id.description), reason: .spam, note: nil)
        try await env.safety.report(.user(pair.right.owner.userID), reason: .spam, note: nil)
        for _ in 0..<10 {
            guard let p = try await Showdown.nextPair(env: env, in: cls) else { break }
            for c in [p.left, p.right] {
                #expect(c.car.id != pair.left.car.id)
                #expect(c.owner.userID != pair.right.owner.userID)
            }
        }
    }

    @Test func judgingEveryPairEmptiesTheClass() async throws {
        let cls = try await classWithPairs()
        var votes = 0
        while let p = try await Showdown.nextPair(env: env, in: cls) {
            try await env.showdown.vote(winner: p.left.car.id, loser: p.right.car.id)
            votes += 1
            #expect(votes < 100)
            if votes >= 100 { break }
        }
        #expect(votes > 0)
        #expect(try await Showdown.nextPair(env: env, in: cls) == nil)
    }

    @Test func rankedKeepsRealPlacesWhenHiding() async throws {
        let list = try await env.showdown.rankings(in: try await classWithPairs(), period: .allTime, limit: 50)
        try #require(list.count >= 2)
        #expect(Showdown.ranked(list, hiding: []).map(\.rank) == Array(1...list.count))
        let hidden: Set<ContentRef> = [ContentRef(kind: .car, id: list[0].car.id.description)]
        let ranked = Showdown.ranked(list, hiding: hidden)
        #expect(ranked.count == list.count - 1)
        #expect(ranked.first?.rank == 2)
        #expect(!ranked.contains { $0.contender.car.id == list[0].car.id })
        let byOwner = Showdown.ranked(list, hiding: [.user(list[1].owner.userID)])
        #expect(!byOwner.contains { $0.contender.owner.userID == list[1].owner.userID })
    }

    @Test func estimatedHPReadsTheCatalogVariant() async throws {
        let withVariant = PreviewSeed.cars.filter { $0.catalogVariantID != nil }
        try #require(!withVariant.isEmpty)
        var known = 0
        for car in withVariant {
            if let hp = await Showdown.estimatedHP(of: car, env: env) {
                known += 1
                #expect(hp.lowerBound > 0 && hp.lowerBound <= hp.upperBound)
            }
        }
        #expect(known > 0)
    }
}
