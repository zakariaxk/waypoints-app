import Core
import Foundation
import Testing
@testable import Backend

@Suite struct GeoTests {
    @Test func ewktIsLongitudeFirst() {
        #expect(Geo.ewkt(Coordinate(latitude: 39.5, longitude: -75.25)) == "SRID=4326;POINT(-75.25 39.5)")
        #expect(Geo.ewkt([Coordinate(latitude: 1, longitude: 2), Coordinate(latitude: 3, longitude: 4)])
            == "SRID=4326;LINESTRING(2.0 1.0,4.0 3.0)")
    }

    @Test func knownPostGISPoint() throws {
        let c = try #require(Geo.point(fromEWKB: "0101000020E61000004A406DD06E4253C09B42DFC42D884340"))
        #expect(abs(c.latitude - 39.06389676) < 1e-7 && abs(c.longitude - -77.03801356) < 1e-7)
    }

    @Test(arguments: [true, false])
    func pointBothByteOrders(_ littleEndian: Bool) throws {
        let hex = ewkb([(-75.123456, 39.654321)], line: false, littleEndian: littleEndian)
        #expect(Geo.point(fromEWKB: hex) == Coordinate(latitude: 39.654321, longitude: -75.123456))
    }

    @Test func pointWithZSkipsAltitude() {
        let hex = ewkb([(1.5, 2.5)], line: false, z: true)
        #expect(Geo.coordinates(fromEWKB: hex) == [Coordinate(latitude: 2.5, longitude: 1.5)])
    }

    @Test(arguments: [true, false])
    func lineString(_ littleEndian: Bool) {
        let pts = [(-75.0, 39.9), (-75.1, 39.95), (-75.2, 40.0)]
        let hex = ewkb(pts, line: true, littleEndian: littleEndian)
        #expect(Geo.coordinates(fromEWKB: hex) == pts.map { Coordinate(latitude: $0.1, longitude: $0.0) })
    }

    @Test func lineWithZ() {
        let hex = ewkb([(1, 2), (3, 4)], line: true, z: true)
        #expect(Geo.coordinates(fromEWKB: hex) == [Coordinate(latitude: 2, longitude: 1), Coordinate(latitude: 4, longitude: 3)])
    }

    @Test func byteaPrefixAccepted() {
        let hex = "\\x" + ewkb([(5, 6)], line: false)
        #expect(Geo.point(fromEWKB: hex) == Coordinate(latitude: 6, longitude: 5))
    }

    @Test func pointWithoutSRID() {
        // 1 = POINT, no SRID flag.
        var bytes: [UInt8] = [1, 1, 0, 0, 0]
        withUnsafeBytes(of: (10.0).bitPattern.littleEndian) { bytes += $0 }
        withUnsafeBytes(of: (20.0).bitPattern.littleEndian) { bytes += $0 }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        #expect(Geo.point(fromEWKB: hex) == Coordinate(latitude: 20, longitude: 10))
    }

    @Test(arguments: [
        "",                                   // empty
        "01",                                 // too short
        "0101000020E610000",                  // odd length
        "zz01000020E6100000",                 // not hex
        "0101000020E6100000000000",           // truncated coordinates
        "0103000020E6100000",                 // polygon: unsupported
    ])
    func malformedIsNil(_ hex: String) {
        #expect(Geo.coordinates(fromEWKB: hex) == nil)
    }

    @Test func truncatedLineIsNil() {
        let hex = ewkb([(1, 2), (3, 4)], line: true)
        #expect(Geo.coordinates(fromEWKB: String(hex.dropLast(16))) == nil)
    }

    @Test func absurdPointCountIsNil() {
        // A count of 0xFFFFFFFF must not allocate or loop.
        let hex = "0102000020E6100000FFFFFFFF"
        #expect(Geo.coordinates(fromEWKB: hex) == nil)
    }

    @Test func geoJSON() {
        let json = #"{"type":"LineString","coordinates":[[-75.1,39.9],[-75.2,40.0,15.0],[7]]}"#
        #expect(Geo.coordinates(fromGeoJSON: json)
            == [Coordinate(latitude: 39.9, longitude: -75.1), Coordinate(latitude: 40.0, longitude: -75.2)])
        #expect(Geo.coordinates(fromGeoJSON: "not json").isEmpty)
        #expect(Geo.coordinates(fromGeoJSON: #"{"type":"Point","coordinates":[1,2]}"#).isEmpty)
    }

    @Test func lengthSumsSegments() {
        let a = Coordinate(latitude: 40, longitude: -75)
        let b = Coordinate(latitude: 40.01, longitude: -75)
        let one = Geo.length(of: [a, b])
        #expect((1_100...1_125).contains(one))
        #expect(abs(Geo.length(of: [a, b, a]) - 2 * one) <= 1)
        #expect(Geo.length(of: [a]) == 0 && Geo.length(of: []) == 0)
    }
}
