import Foundation
import SwiftProtobuf
import Testing
@testable import WireProtocol

/// Golden bytes come from the Go gateway's `server/internal/wire` types marshalled with
/// `proto.MarshalOptions{Deterministic: true}`: the same values must encode to the same bytes in
/// Swift, and the Go bytes must decode to the same values.
@Suite struct WireProtocolTests {
    static func hex(_ s: String) -> Data {
        var data = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            data.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return data
    }

    func check<M: SwiftProtobuf.Message & Equatable>(_ message: M, golden: String) throws {
        let bytes: Data = try message.serializedBytes()
        #expect(bytes == Self.hex(golden))
        #expect(try M(serializedBytes: Self.hex(golden)) == message)
        #expect(try M(serializedBytes: bytes) == message)
    }

    @Test func constants() {
        #expect(WireProtocol.protocolVersion == 1)
        #expect(WireProtocol.path == "/v1/rt")
    }

    @Test func hello() throws {
        var frame = Waypoints_V1_ClientFrame()
        frame.hello = .with { $0.accessToken = "tok"; $0.protocol = 1; $0.appVersion = "1.0" }
        try check(frame, golden: "0a0c0a03746f6b10011a03312e30")
    }

    @Test func location() throws {
        var frame = Waypoints_V1_ClientFrame()
        frame.location = .with {
            $0.seq = 7; $0.latE7 = 515_074_000; $0.lngE7 = -1_278_000; $0.headingDeg = 90
            $0.speedCms = 1234; $0.accuracyM = 5; $0.clientMs = 1_700_000_000_123
        }
        try check(frame, golden: "121a080715d067b31e1dd07fecff205a28d209300538fbd095ffbc31")
    }

    @Test func viewport() throws {
        var frame = Waypoints_V1_ClientFrame()
        frame.viewport = .with { $0.minLatE7 = -10; $0.minLngE7 = -20; $0.maxLatE7 = 30; $0.maxLngE7 = 40 }
        try check(frame, golden: "1a140df6ffffff15ecffffff1d1e0000002528000000")
    }

    @Test func homeZones() throws {
        var frame = Waypoints_V1_ClientFrame()
        frame.homeZones = .with { $0.zones = [.with { $0.latE7 = 1; $0.lngE7 = -1; $0.radiusM = 300 }] }
        try check(frame, golden: "420f0a0d0d0100000015ffffffff18ac02")
    }

    @Test func leaveConvoy() throws {
        var frame = Waypoints_V1_ClientFrame()
        frame.leaveConvoy = Waypoints_V1_LeaveConvoy()
        try check(frame, golden: "3200")
    }

    @Test func batch() throws {
        var frame = Waypoints_V1_ServerFrame()
        frame.batch = .with {
            $0.serverMs = 5
            $0.updates = [.with {
                $0.uid = 42; $0.latE7 = 100; $0.lngE7 = -200; $0.headingDeg = 360; $0.tier = .approx; $0.ageDs = 3
                $0.info = .with {
                    $0.relation = .friend; $0.markerIcon = "m"; $0.paintRgb = 0xFF8800; $0.displayName = "A"; $0.carLabel = "B"
                }
            }]
            $0.gone = [1, 300]
            $0.aggregates = [.with { $0.h3 = 9; $0.count = 2 }]
        }
        try check(frame, golden: "123408051225082a15640000001d38ffffff20e802280230034210080112016d208090fe072a01413201421a0301ac02220408091002")
    }

    @Test func error() throws {
        var frame = Waypoints_V1_ServerFrame()
        frame.error = .with { $0.code = .slowConsumer; $0.message = "x" }
        try check(frame, golden: "22050804120178")
    }

    @Test func convoy() throws {
        var frame = Waypoints_V1_ServerFrame()
        frame.convoy = .with {
            $0.convoyID = "c1"; $0.leaderUid = 2; $0.memberUids = [2, 3]
            $0.destination = .with { $0.latE7 = 1; $0.lngE7 = 2; $0.name = "D" }
            $0.routePolyline = Data("_p~iF".utf8)
            $0.regroup = .with { $0.latE7 = 3; $0.lngE7 = 4; $0.setMs = 6 }
            $0.ended = true
        }
        try check(frame, golden: "2a300a02633110021a020203220d0d0100000015020000001a01442a055f707e6946320c0d03000000150400000018063801")
    }

    @Test func mapEvent() throws {
        var frame = Waypoints_V1_ServerFrame()
        frame.mapEvent = .with {
            $0.kind = .help; $0.id = "h"; $0.op = .remove; $0.latE7 = -5; $0.lngE7 = 6; $0.subtype = "flat_tire"; $0.title = "t"
        }
        try check(frame, golden: "321f0803120168180225fbffffff2d060000003209666c61745f746972653a0174")
    }

    /// Messages without a Go golden still survive a round trip with every field set.
    @Test func roundTripRest() throws {
        var frames: [Waypoints_V1_ClientFrame] = []
        var f = Waypoints_V1_ClientFrame()
        f.ping = .with { $0.clientMs = .max }
        frames.append(f)
        f.joinConvoy = .with { $0.convoyID = "abc" }
        frames.append(f)
        f.refreshToken = .with { $0.accessToken = "new" }
        frames.append(f)
        for frame in frames {
            #expect(try Waypoints_V1_ClientFrame(serializedBytes: frame.serializedBytes() as Data) == frame)
        }

        var s = Waypoints_V1_ServerFrame()
        s.welcome = .with { $0.uid = 1; $0.serverMs = 2; $0.tickMs = 100; $0.node = "n1" }
        #expect(try Waypoints_V1_ServerFrame(serializedBytes: s.serializedBytes() as Data) == s)
        s.pong = .with { $0.clientMs = 3; $0.serverMs = 4 }
        #expect(try Waypoints_V1_ServerFrame(serializedBytes: s.serializedBytes() as Data) == s)
    }

    /// `info` is `optional`: absent and empty are different on the wire.
    @Test func optionalInfoPresence() throws {
        var update = Waypoints_V1_EntityUpdate()
        update.uid = 1
        #expect(!update.hasInfo)
        update.info = Waypoints_V1_EntityInfo()
        let decoded = try Waypoints_V1_EntityUpdate(serializedBytes: update.serializedBytes() as Data)
        #expect(decoded.hasInfo)
    }

    /// A newer gateway's unknown enum value decodes as `.UNRECOGNIZED`, not a failure.
    @Test func unknownEnumValue() throws {
        // MapEvent.kind = 9 (field 1, varint).
        let event = try Waypoints_V1_MapEvent(serializedBytes: Data([0x08, 0x09]))
        #expect(event.kind == .UNRECOGNIZED(9))
    }

    @Test func garbageFails() {
        #expect(throws: (any Error).self) { try Waypoints_V1_ServerFrame(serializedBytes: Data([0x0a, 0xff])) }
    }
}
