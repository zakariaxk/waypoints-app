import Core
import Foundation
import WireProtocol

// The decisions `LiveRealtimeService` makes, as plain values so they are testable without a socket.

/// Why a connection ended, and so what the reconnect loop does next.
enum ConnectionEnd: Error, Equatable {
    /// Closed, timed out, slow consumer (4008), token expired: back off and reconnect.
    case retry
    /// The gateway speaks another protocol version; retrying cannot help.
    case fatal
    /// SAFE-7: the account is suspended. Stop and tell the shell.
    case suspended

    /// The close reason the gateway sends with its close frame, used when the `Error` frame
    /// before it was lost.
    init(closeReason: Data?) {
        switch closeReason.map({ String(decoding: $0, as: UTF8.self) }) {
        case "suspended": self = .suspended
        case "unsupported protocol": self = .fatal
        default: self = .retry
        }
    }
}

/// What an `Error` frame asks of the client.
enum ErrorAction: Equatable {
    case ignore
    /// `JoinConvoy` was refused: the convoy ended or this user left it while offline.
    case dropConvoy
    case end(ConnectionEnd)

    init(_ error: Waypoints_V1_Error) {
        switch (error.code, error.message) {
        case (.protocolVersion, _): self = .end(.fatal)
        case (.unauthorized, "suspended"): self = .end(.suspended)
        case (.unauthorized, "not a convoy member"): self = .dropConvoy
        // Every other error the gateway follows with a close, which ends the receive loop.
        default: self = .ignore
        }
    }
}

/// Full-jitter reconnect backoff (plan 3.2): the wait is uniform in `0...ceiling`, where the
/// ceiling is 0.5 s doubling per attempt up to 30 s. A connection live for 30 s resets it.
struct ReconnectSchedule {
    static let base: TimeInterval = 0.5
    static let cap: TimeInterval = 30
    static let stableAfter: TimeInterval = 30

    private(set) var attempt = 0

    /// Records a dropped connection and returns the attempt number to back off for.
    mutating func dropped(liveFor: TimeInterval?) -> Int {
        attempt = (liveFor ?? 0) >= Self.stableAfter ? 1 : attempt + 1
        return attempt
    }

    static func ceiling(attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        // Past 2^6 the cap has long been reached; clamping keeps `pow` finite.
        return min(cap, base * pow(2, Double(min(attempt, 16) - 1)))
    }
}

/// The uids currently on the map, so a reconnect can report what disappeared meanwhile.
/// The gateway has no replay: whatever the first `Batch` after a reconnect omits is gone.
struct VisibleEntities {
    private(set) var visible: Set<RealtimeUID> = []
    private var stale: Set<RealtimeUID>?

    mutating func disconnected() {
        if !visible.isEmpty { stale = visible.union(stale ?? []) }
        visible.removeAll()
    }

    /// Everything still shown from before the last disconnect, now reported gone (sign-out).
    mutating func dropStale() -> [RealtimeUID] {
        defer { stale = nil }
        return Array(stale ?? [])
    }

    mutating func apply(_ batch: Waypoints_V1_Batch) -> [ServerEvent] {
        var gone = batch.gone
        if let stale {
            self.stale = nil
            gone += stale.subtracting(batch.updates.map(\.uid)).subtracting(gone)
        }
        var events: [ServerEvent] = []
        if !batch.updates.isEmpty {
            visible.formUnion(batch.updates.map(\.uid))
            events.append(.entities(batch.updates.map(WireMapping.entity)))
        }
        if !gone.isEmpty {
            visible.subtract(gone)
            events.append(.gone(gone))
        }
        if !batch.aggregates.isEmpty {
            events.append(.aggregates(batch.aggregates.map(WireMapping.aggregate)))
        }
        return events
    }
}

/// The gateway accepts a `SetHomeZones` burst of 3, then one per 5 s, and drops the rest
/// silently, which would leave it fuzzing against stale zones. One send per 5 s never trips it.
struct ZoneThrottle {
    static let interval: TimeInterval = 5
    var lastSent: Date?

    /// Seconds to wait before the next send may go out.
    func delay(now: Date) -> TimeInterval {
        guard let lastSent else { return 0 }
        return max(0, Self.interval - now.timeIntervalSince(lastSent))
    }
}
