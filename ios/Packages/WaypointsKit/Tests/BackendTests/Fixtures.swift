import Foundation
@testable import Backend

/// Decodes a PostgREST JSON body with the decoder every live repository uses.
func decode<T: Decodable>(_ json: String) throws -> T {
    try Coders.decoder().decode(T.self, from: Data(json.utf8))
}

/// Encodes a request body with the encoder every live repository uses, as a JSON object.
func encodeObject(_ value: some Encodable) throws -> [String: Any] {
    let data = try Coders.encoder().encode(value)
    return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] ?? [:]
}

func utc(_ s: String) -> Date { PostgresDate.parse(s)! }

let uA = "3f2c8a3e-7b55-4c3a-9a61-0d8e2b1f4c01"
let uB = "9b1d4e2a-1c3f-4e5d-8a7b-6c5d4e3f2a10"
let uC = "c0ffee00-0000-4000-8000-000000000003"

/// Hex EWKB with SRID 4326 for a point or line, little- or big-endian, optionally with Z.
func ewkb(_ coords: [(lng: Double, lat: Double)], line: Bool, littleEndian: Bool = true, z: Bool = false) -> String {
    var bytes: [UInt8] = [littleEndian ? 1 : 0]
    func u32(_ v: UInt32) { let b = littleEndian ? v.littleEndian : v.bigEndian; withUnsafeBytes(of: b) { bytes += $0 } }
    func f64(_ v: Double) { let b = littleEndian ? v.bitPattern.littleEndian : v.bitPattern.bigEndian; withUnsafeBytes(of: b) { bytes += $0 } }
    u32((line ? 2 : 1) | 0x2000_0000 | (z ? 0x8000_0000 : 0))
    u32(4326)
    if line { u32(UInt32(coords.count)) }
    for c in coords { f64(c.lng); f64(c.lat); if z { f64(12.5) } }
    return bytes.map { String(format: "%02X", $0) }.joined()
}
