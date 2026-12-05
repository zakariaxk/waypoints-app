import Foundation

// Section 5.5: achievements, race results. Keys and unlocks: section 9.8.

public struct Achievement: Hashable, Sendable, Codable {
    public let userID: UserID
    public let key: String
    public var earnedAt: Date
    public init(userID: UserID, key: String, earnedAt: Date = .now) {
        self.userID = userID; self.key = key; self.earnedAt = earnedAt
    }
}

/// Progress toward one achievement key, e.g. "Rally: get 10 reports confirmed. You're at 6."
public struct AchievementProgress: Hashable, Sendable, Codable {
    public let key: String
    public var current: Int
    public var target: Int
    public var earnedAt: Date?
    public init(key: String, current: Int, target: Int, earnedAt: Date? = nil) {
        self.key = key; self.current = current; self.target = target; self.earnedAt = earnedAt
    }
}

public struct RaceResult: Identifiable, Hashable, Sendable, Codable {
    public let id: RaceResultID
    public let userID: UserID
    public let carID: CarID
    public var mods: [String]
    public var reactionMs: Int
    public var etMs: Int
    public var trapMphX10: Int
    public var sixtyFtMs: Int
    public var inputLog: Data                 // ghost replay, ≤4 KB
    public var createdAt: Date
    /// `PerformanceModelVersion.current` when the run was recorded; rows before the column are 1.
    public var modelVersion: Int
    public init(id: RaceResultID = RaceResultID(), userID: UserID, carID: CarID, mods: [String], reactionMs: Int,
                etMs: Int, trapMphX10: Int, sixtyFtMs: Int, inputLog: Data, createdAt: Date = .now, modelVersion: Int = 1) {
        self.id = id; self.userID = userID; self.carID = carID; self.mods = mods; self.reactionMs = reactionMs
        self.etMs = etMs; self.trapMphX10 = trapMphX10; self.sixtyFtMs = sixtyFtMs; self.inputLog = inputLog
        self.createdAt = createdAt; self.modelVersion = modelVersion
    }
}

/// What one achievement key unlocks (plan 9.8): a vehicle marker icon or a marker trail.
public struct Unlock: Hashable, Sendable {
    public let key: String
    /// The `MapIconSet` silhouette or trail name.
    public let name: String
    public let trail: Bool
}

public extension Unlock {
    /// Every unlock, one per achievement key. Participation only, never road speed (plan 9.8).
    static let all: [Unlock] = [
        ("first_meet", "lowrider"), ("host_3", "safety_car"), ("reports_10", "rally"), ("reports_50", "lifted_truck"),
        ("spots_25", "shooting_brake"), ("spots_100", "woody_wagon"), ("roads_5", "targa"), ("build_10", "restomod"),
        ("showdown_top10", "wide_body"), ("convoy_lead", "flatbed"), ("strip_12s", "drift"), ("strip_10s", "time_attack"),
        ("teams_join", "dually"), ("meets_5", "fastback_classic"), ("friends_5", "microcar"), ("convoy_3", "van_camper"),
        ("listing_1", "ute"), ("showdown_50", "gt_wing_hatch"), ("build_25", "rat_rod"), ("venue_5", "box_truck"),
    ].map { Unlock(key: $0.0, name: $0.1, trail: false) } + [
        ("reports_1", "dash"), ("meets_1", "double"), ("convoy_1", "chevrons"), ("spots_5", "dots"),
        ("strip_1", "checker"), ("roads_1", "tread"), ("posts_5", "comet"),
    ].map { Unlock(key: $0.0, name: $0.1, trail: true) }

    static let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
    static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
}
