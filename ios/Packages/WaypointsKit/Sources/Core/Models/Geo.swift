import Foundation

public struct Coordinate: Hashable, Sendable, Codable {
    public var latitude, longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Great-circle distance in meters (haversine).
    public func distance(to other: Coordinate) -> Double {
        let r = 6_371_000.0
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLng = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// A latitude/longitude bounding box, the shape of `SetViewport` and the `*_in_bbox` RPCs.
public struct MapRegion: Hashable, Sendable, Codable {
    public var minLatitude: Double
    public var minLongitude: Double
    public var maxLatitude: Double
    public var maxLongitude: Double

    public init(minLatitude: Double, minLongitude: Double, maxLatitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.minLongitude = minLongitude
        self.maxLatitude = maxLatitude
        self.maxLongitude = maxLongitude
    }

    public init(center: Coordinate, latitudeDelta: Double, longitudeDelta: Double) {
        self.init(
            minLatitude: center.latitude - latitudeDelta / 2,
            minLongitude: center.longitude - longitudeDelta / 2,
            maxLatitude: center.latitude + latitudeDelta / 2,
            maxLongitude: center.longitude + longitudeDelta / 2
        )
    }

    public var center: Coordinate {
        Coordinate(latitude: (minLatitude + maxLatitude) / 2, longitude: (minLongitude + maxLongitude) / 2)
    }
    public var latitudeDelta: Double { maxLatitude - minLatitude }
    public var longitudeDelta: Double { maxLongitude - minLongitude }

    public func contains(_ c: Coordinate) -> Bool {
        (minLatitude...maxLatitude).contains(c.latitude) && (minLongitude...maxLongitude).contains(c.longitude)
    }
}

/// Google encoded polyline, precision 5: the convoy route format (`ConvoyState.routePolyline`),
/// the one a cruise's saved road or a loop is sent in (MEET-13, ROAD-6).
public enum Polyline {
    public static func encode(_ path: [Coordinate]) -> String {
        var out = ""
        var lastLat = 0, lastLng = 0
        for c in path {
            let lat = Int((c.latitude * 1e5).rounded()), lng = Int((c.longitude * 1e5).rounded())
            append(lat - lastLat, to: &out)
            append(lng - lastLng, to: &out)
            lastLat = lat; lastLng = lng
        }
        return out
    }

    private static func append(_ delta: Int, to out: inout String) {
        var v = delta < 0 ? ~(delta << 1) : delta << 1
        while v >= 0x20 {
            out.unicodeScalars.append(Unicode.Scalar(UInt8((0x20 | (v & 0x1f)) + 63)))
            v >>= 5
        }
        out.unicodeScalars.append(Unicode.Scalar(UInt8(v + 63)))
    }

    /// The whole points in `data`; a truncated tail is dropped.
    public static func decode(_ data: Data) -> [Coordinate] {
        let bytes = [UInt8](data)
        var out: [Coordinate] = []
        var lat = 0, lng = 0, i = 0
        func chunk() -> Int? {
            var shift = 0, result = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return result }
            }
            return nil
        }
        while i < bytes.count {
            guard let dLat = chunk(), let dLng = chunk() else { break }
            lat += (dLat & 1) != 0 ? ~(dLat >> 1) : (dLat >> 1)
            lng += (dLng & 1) != 0 ? ~(dLng >> 1) : (dLng >> 1)
            out.append(Coordinate(latitude: Double(lat) / 1e5, longitude: Double(lng) / 1e5))
        }
        return out
    }
}
