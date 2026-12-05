import Foundation
import Testing
@testable import Core

/// Ground truth from h3-go v4.5.0 (the gateway's dependency): `LatLngToCell` at resolutions
/// 0–15 for cities on every face, the equator, both poles, and twelve pentagons.
private let vectors: [(UInt64, Double, Double)] = [
    (0x802bfffffffffff, 39.992580193703, -70.148995477038),
    (0x8029fffffffffff, 40.131716637646, -124.760729933689),
    (0x80bffffffffffff, -34.388445323561, 154.182297755288),
    (0x8007fffffffffff, 69.663452949821, -30.968044606549),
    (0x8075fffffffffff, 2.300882111627, -5.245390296777),
    (0x8001fffffffffff, 79.242398509759, 38.023407007970),
    (0x80f3fffffffffff, -79.242398509759, -141.976592992030),
    (0x802ffffffffffff, 39.547652536884, 143.635751768290),
    (0x812a3ffffffffff, 39.992580193703, -70.148995477038),
    (0x81283ffffffffff, 40.131716637646, -124.760729933689),
    (0x81be3ffffffffff, -34.388445323561, 154.182297755288),
    (0x81077ffffffffff, 64.505409741486, -18.180080498993),
    (0x81757ffffffffff, 2.097907640587, 0.499473284286),
    (0x81033ffffffffff, 86.889885017612, -110.584833587046),
    (0x81f2bffffffffff, -86.911628077359, -138.887201518689),
    (0x812f7ffffffffff, 32.201753780731, 141.248808895429),
    (0x842a135ffffffff, 40.046535289623, -74.994295077936),
    (0x8428309ffffffff, 37.790261155804, -122.345478597884),
    (0x84be0e3ffffffff, -33.741069082926, 151.285766659616),
    (0x84075ddffffffff, 64.302860182619, -22.057631543625),
    (0x84754a9ffffffff, -0.178300699391, -0.054174542565),
    (0x8403263ffffffff, 89.958596808163, -50.396941349731),
    (0x84f2939ffffffff, -89.958596808163, 129.603058650285),
    (0x842f5a3ffffffff, 35.868823018577, 139.681223705583),
    (0x852a134ffffffff, 39.914633472011, -75.089499640162),
    (0x85283083fffffff, 37.790261155804, -122.345478597884),
    (0x85be0e37fffffff, -33.901586202174, 151.223481472583),
    (0x85075dd7fffffff, 64.197804740035, -21.838387741853),
    (0x85754e67fffffff, 0.063684072372, -0.015291109428),
    (0x85032637fffffff, 89.818557346386, 3.401974673068),
    (0x85f29397fffffff, -89.830528887872, -157.300880232887),
    (0x852f5a37fffffff, 35.720113560995, 139.639553653049),
    (0x872a134e1ffffff, 39.935625045089, -75.017096220674),
    (0x872830828ffffff, 37.773515097238, -122.418271036925),
    (0x87be0e35cffffff, -33.860787888769, 151.212958318174),
    (0x87075dd4bffffff, 64.143701421134, -21.954570697824),
    (0x87754e64dffffff, 0.010313775839, 0.003088358389),
    (0x870326352ffffff, 89.900427378317, 4.991866810374),
    (0x87f293953ffffff, -89.896587629448, -166.748768878458),
    (0x872f5a363ffffff, 35.683320249704, 139.651469424627),
    (0x882a134e15fffff, 39.937855419050, -75.027762132750),
    (0x8828308281fffff, 37.773515097238, -122.418271036925),
    (0x88be0e35cbfffff, -33.868060835131, 151.206362091038),
    (0x88075dd4bdfffff, 64.150574756993, -21.944369551972),
    (0x88754e6499fffff, -0.001809322939, -0.002710379755),
    (0x880326352dfffff, 89.902940535582, 9.769404110204),
    (0x88f2939535fffff, -89.902940535582, -170.230595889795),
    (0x882f5a363bfffff, 35.676442466912, 139.646373780295),
    (0x892a134e14fffff, 39.935165297293, -75.029704009259),
    (0x8928308280fffff, 37.776702349436, -122.418459323183),
    (0x89be0e35cbbffff, -33.867338589226, 151.210411566524),
    (0x89075dd4b8bffff, 64.145428527135, -21.941828841079),
    (0x89754e64993ffff, 0.000585770142, -0.001041818370),
    (0x890326352d7ffff, 89.899679963443, 9.953346504165),
    (0x89f29395357ffff, -89.899978722728, -169.367393916472),
    (0x892f5a363bbffff, 35.677253117156, 139.649772212444),
    (0x8f2a134e14dc56a, 39.934800757254, -75.030694826162),
    (0x8f28308280e6c59, 37.775272154777, -122.418303156124),
    (0x8fbe0e35cbad0a8, -33.868799846941, 151.209294038556),
    (0x8f075dd4b890c2e, 64.146597387401, -21.942594096151),
    (0x8f754e64992d6d8, 0.000002077039, 0.000002363230),
    (0x8f0326352d4282e, 89.900000610633, 10.002088198771),
    (0x8ff293953573c23, -89.900003187617, -169.999404571087),
    (0x8f2f5a363ba005a, 35.676198744184, 139.650300284664),
    (0x8009fffffffffff, 64.700000127935, 10.536199075468),
    (0x801dfffffffffff, 50.103201482241, -143.478490015025),
    (0x8031fffffffffff, 39.100000033976, 122.300000407787),
    (0x804dfffffffffff, 23.717925271223, -67.132326366436),
    (0x830800fffffffff, 64.700000127935, 10.536199075468),
    (0x831c00fffffffff, 50.103201482241, -143.478490015025),
    (0x833000fffffffff, 39.100000033976, 122.300000407787),
    (0x834c00fffffffff, 23.717925271223, -67.132326366436),
    (0x8808000001fffff, 64.700000127935, 10.536199075468),
    (0x881c000001fffff, 50.103201482241, -143.478490015025),
    (0x8830000001fffff, 39.100000033976, 122.300000407787),
    (0x884c000001fffff, 23.717925271223, -67.132326366436),
]

@Suite struct H3CellTests {
    @Test func decodesEveryVectorWithinAMicrodegree() {
        for (index, lat, lng) in vectors {
            let c = H3Cell.center(index)
            #expect(abs(c.latitude - lat) < 1e-6, "lat \(String(index, radix: 16))")
            // Longitude wraps at ±180.
            let dLng = abs(c.longitude - lng).truncatingRemainder(dividingBy: 360)
            #expect(min(dLng, 360 - dLng) < 1e-6, "lng \(String(index, radix: 16))")
        }
    }

    @Test func cellAggregateCarriesTheDecodedCentre() {
        let (index, lat, lng) = vectors.first { H3Cell.resolution($0.0) == 8 }!
        let agg = CellAggregate(h3: index, count: 7)
        #expect(agg.count == 7 && agg.h3 == index)
        #expect(abs(agg.coordinate.latitude - lat) < 1e-6 && abs(agg.coordinate.longitude - lng) < 1e-6)
    }

    @Test func indexBits() {
        let h: UInt64 = 0x8828308281fffff
        #expect(H3Cell.resolution(h) == 8)
        #expect(H3Cell.baseCell(h) == 20)
        #expect(H3Cell.digit(h, 9) == 7)  // unused digits are 7
        var g = h
        H3Cell.setDigit(&g, 1, 5)
        #expect(H3Cell.digit(g, 1) == 5 && H3Cell.resolution(g) == 8)
        #expect(H3Cell.leadingNonZeroDigit(0x8001fffffffffff) == 0)
    }

    @Test func digitRotationIsASixCycle() {
        for d in 1...6 {
            var x = d
            for _ in 0..<6 { x = H3Cell.rotateDigit60cw(x) }
            #expect(x == d)
            #expect(H3Cell.rotateDigit60cw(d) != d)
        }
        #expect(H3Cell.rotateDigit60cw(0) == 0)
        #expect(H3Cell.rotate60cw(0x8001fffffffffff) == 0x8001fffffffffff)  // res 0: nothing to rotate
    }

    @Test func ijkNormalizeAndRotate() {
        var c = H3Cell.IJK(i: 2, j: -1, k: 3)
        c.normalize()
        #expect(min(c.i, c.j, c.k) == 0 && c.i >= 0 && c.j >= 0 && c.k >= 0)
        var r = H3Cell.IJK(i: 1, j: 0, k: 0)
        r.rotate60ccw(); r.rotate60cw()
        #expect(r == H3Cell.IJK(i: 1, j: 0, k: 0))
        var n = H3Cell.IJK()
        n.neighbor(0); n.neighbor(7)
        #expect(n == H3Cell.IJK())
        #expect(H3Cell.posAngle(-.pi / 2) == 3 * .pi / 2)
        #expect(abs(H3Cell.posAngle(2 * .pi + 1) - 1) < 1e-12)
        #expect(H3Cell.unitScale(0) == 1 && H3Cell.unitScale(4) == 49)
    }
}
