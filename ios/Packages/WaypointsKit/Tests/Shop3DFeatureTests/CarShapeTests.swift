import Testing
@testable import Shop3DFeature

@Suite struct CarShapeTests {
    @Test(arguments: [("sedan", CarShape.Kind.sedan), ("woody_wagon", .sedan), ("kei", .hatch), ("rally", .hatch),
                      ("suv", .suv), ("van_camper", .suv), ("pickup", .truck), ("flatbed", .truck),
                      ("coupe", .coupe), ("muscle", .coupe), ("sport_bike", .coupe), ("", .coupe)])
    func classFromMarkerIcon(_ name: String, _ kind: CarShape.Kind) {
        #expect(CarShape(className: name).kind == kind)
    }

    @Test(arguments: CarShape.Kind.allCases)
    func proportionsHold(_ kind: CarShape.Kind) {
        let s = CarShape.for(kind)
        #expect(s.wheelbase < s.length && s.track > 0 && s.cabinFront < s.cabinRear)
        #expect((0...1).contains(s.cabinFront) && (0...1).contains(s.cabinRear))
        #expect(s.wheelRadius * 2 < s.hullHeight + s.cabinHeight)
    }
}
