import RealityKit
import SwiftUI
import Testing
import VehicleCatalog
@testable import Core
@testable import Shop3DFeature

@MainActor
@Suite(.serialized) struct ShopModelTests {
    let mustang = PreviewSeed.cars[0]

    @Test func startsFromTheCarsPaintAndStance() {
        let model = ShopModel(car: mustang, shapeClass: "pony")
        #expect(model.customHex == mustang.colorHex && model.family == nil)
        #expect(model.paintHex == mustang.colorHex)
        #expect(model.clearance == .lowered && model.wheelStyle == .spokes)
        // No hex: the family names the paint; neither: the neutral grey.
        var plain = mustang
        plain.colorHex = nil
        #expect(ShopModel(car: plain, shapeClass: "pony").family == .blue)
        plain.colorFamily = nil
        #expect(ShopModel(car: plain, shapeClass: "pony").paintHex == "#5E6266")
    }

    @Test func swapsUpdateStateWithoutAScene() {
        let model = ShopModel(car: mustang, shapeClass: "coupe")
        model.pickFamily(.red)
        #expect(model.family == .red && model.customHex == nil && model.paintHex == PaintFamily.red.hex)
        model.pickCustom()
        #expect(model.customHex == mustang.colorHex && model.family == nil)
        model.pickWheels(.mesh)
        #expect(model.wheelStyle == .mesh)
        model.pickClearance(.slammed)
        #expect(model.clearance == .slammed)
        model.toggleSplitter(true)
        model.toggleWing(true)
        #expect(model.splitterOn && model.wingOn)
        model.toggleSplitter(false)
        model.toggleWing(false)
        #expect(!model.splitterOn && !model.wingOn)
    }

    @Test func aCarWithoutItsOwnPaintKeepsTheFamily() {
        var plain = mustang
        plain.colorHex = nil
        let model = ShopModel(car: plain, shapeClass: "coupe")
        model.pickCustom()
        #expect(model.customHex == nil && model.family == .blue)
    }
}

@MainActor
@Suite(.serialized) struct CarBuilderTests {
    @Test(arguments: WheelStyle.allCases)
    func buildsAFourWheelCar(_ style: WheelStyle) {
        let shape = CarShape(className: "coupe")
        let car = CarBuilder.car(shape: shape, paintHex: "#2B4C7E", wheelStyle: style)
        #expect(car.wheelsRoot.children.count == 4)
        CarBuilder.setWheels(.steelie, on: car.wheelsRoot, shape: shape)
        #expect(car.wheelsRoot.children.count == 4)
        for (c, drop) in [(Clearance.stock, Float(0)), (.lowered, 0.05), (.slammed, 0.10)] {
            CarBuilder.apply(clearance: c, to: car)
            #expect(abs(car.body.position.y + drop) < 0.0001)
        }
        CarBuilder.apply(paintHex: "#FF0000", to: car)
        CarBuilder.apply(paintHex: "not a colour", to: car)
        #expect(CarBuilder.splitter(shape: shape) is ModelEntity)
        #expect(!CarBuilder.wing(shape: shape).children.isEmpty)
    }
}

@MainActor
@Suite(.serialized) struct ShopViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let registry = FeatureRegistry()
        Shop3DFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.presentation(for: .shop(CarID())) == .fullScreen)
        #expect(registry.routes[.shop]?.view(.settings) == nil)
        let routes: [Route] = [.shop(PreviewSeed.cars[0].id), .shop(CarID())]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.6) == 1 + routes.count)
    }

    @Test func theShopRendersEachStance() async {
        for c in Clearance.allCases {
            var car = PreviewSeed.cars[0]
            car.clearance = c
            await render(NavigationStack { ShopView(car: car, shapeClass: "pickup") }, for: 0.3)
        }
    }
}
