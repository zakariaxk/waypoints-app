import Core
import Foundation
import Testing
@testable import GuidesFeature

private func guide(_ task: String, make: String = "Honda", model: String? = nil, votes: Int = 0,
                   time: (Int, Int) = (30, 30), parts: [GuidePart] = []) -> Guide {
    Guide(id: GuideID(), task: task, make: make, model: model, difficulty: 2, timeMinMinutes: time.0,
          timeMaxMinutes: time.1, parts: parts, votesCount: votes)
}
private func car(_ make: String, _ model: String) -> Car { Car(ownerID: UserID(), year: 2006, make: make, model: model) }

@Suite struct GuideTimeTests {
    @Test(arguments: [((45, 45), "45 min"), ((20, 40), "20–40 min"), ((60, 60), "1 h"), ((60, 120), "1–2 h"),
                      ((90, 90), "1.5 h"), ((30, 90), "0.5–1.5 h")])
    func label(_ minutes: (Int, Int), _ expected: String) {
        #expect(GuideLogic.timeLabel(guide("Oil change", time: minutes)) == expected)
    }
}

@Suite struct GuideMatchTests {
    @Test func makeWideGuideCoversEveryModel() {
        #expect(GuideLogic.covers(guide("Brake pads"), car("Honda", "S2000")))
        #expect(GuideLogic.covers(guide("Brake pads", make: "HONDA"), car("Honda", "Civic")))
        #expect(!GuideLogic.covers(guide("Brake pads"), car("Mazda", "Miata")))
    }

    @Test func modelGuideCoversItsModelOnly() {
        let g = guide("Clutch", model: "S2000")
        #expect(GuideLogic.covers(g, car("Honda", "S2000 CR")))
        #expect(!GuideLogic.covers(g, car("Honda", "Civic")))
    }

    @Test func forCarsDedupesAndSortsByVotes() {
        let a = guide("Alignment", votes: 3), b = guide("Brake pads", votes: 9), c = guide("Clutch", model: "S2000", votes: 9)
        let other = guide("Spark plugs", make: "Mazda", votes: 50)
        let cars = [car("Honda", "S2000"), car("Honda", "Civic")]
        #expect(GuideLogic.forCars(cars, guides: [a, b, c, other, a]).map(\.task) == ["Brake pads", "Clutch", "Alignment"])
        #expect(GuideLogic.forCars([], guides: [a]).isEmpty)
    }
}

@Suite struct GuideCostTests {
    @Test func costsAreEstimates() {
        #expect(GuideLogic.costLabel(GuidePart(name: "Pads", estCostCentsLow: 4_000, estCostCentsHigh: 6_000)) == "est. $40–$60")
        #expect(GuideLogic.costLabel(GuidePart(name: "Clip", estCostCentsLow: 2_500, estCostCentsHigh: 2_500)) == "est. $25")
    }
}
