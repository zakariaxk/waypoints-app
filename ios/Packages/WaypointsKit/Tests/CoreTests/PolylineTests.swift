import Foundation
import Testing
@testable import Core

@Suite struct PolylineTests {
    private let reference = [Coordinate(latitude: 38.5, longitude: -120.2), Coordinate(latitude: 40.7, longitude: -120.95),
                             Coordinate(latitude: 43.252, longitude: -126.453)]

    @Test func encodesGooglesReferenceVector() {
        #expect(Polyline.encode(reference) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        #expect(Polyline.encode([]) == "")
        // A repeated point is a zero delta: "??".
        #expect(Polyline.encode([reference[0], reference[0]]) == "_p~iF~ps|U??")
    }

    @Test func decodesGooglesReferenceVector() {
        #expect(Polyline.decode(Data("_p~iF~ps|U_ulLnnqC_mqNvxq`@".utf8)) == reference)
    }

    @Test func emptyAndTruncatedInputYieldOnlyWholePoints() {
        #expect(Polyline.decode(Data()).isEmpty)
        // The first point's latitude alone: no longitude, so no point.
        #expect(Polyline.decode(Data("_p~iF".utf8)).isEmpty)
        // One whole point and half of the next.
        #expect(Polyline.decode(Data("_p~iF~ps|U_ulL".utf8)) == [reference[0]])
        // A chunk that never terminates (every byte has the continuation bit).
        #expect(Polyline.decode(Data("~~~~".utf8)).isEmpty)
    }

    @Test func roundTripsAtFiveDecimals() {
        let path = [Coordinate(latitude: 39.94051, longitude: -75.00944), Coordinate(latitude: -33.86882, longitude: 151.20929),
                    Coordinate(latitude: 0, longitude: 0), Coordinate(latitude: 89.99999, longitude: -179.99999)]
        #expect(Polyline.decode(Data(Polyline.encode(path).utf8)) == path)
    }
}
