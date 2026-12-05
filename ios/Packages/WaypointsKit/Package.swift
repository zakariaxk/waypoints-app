// swift-tools-version: 6.0
// Waypoints client modules. Layout and layer rules: docs/PLAN.md section 4.1.
// Only W0-A and integration packages edit this file (plan section 4.2).

import Foundation
import PackageDescription

// Layer 1 libraries any feature may use. Infrastructure clients (Backend, GatewayAPI,
// RealtimeClient, LocationKit) are reached by features only through `Core` protocols in
// `AppEnvironment`, so features do not depend on them.
let featureDependencies: [Target.Dependency] = [
    "Core", "DesignSystem", "SafetyKit", "VehicleCatalog", "PerformanceModel", "EngineAudio",
]

// Each module's copy lives in its own String Catalog (plan 9.10, PRD L10N-1; tools/l10n/extract.py).
let stringCatalog: [Resource] = [.process("Resources/Localizable.xcstrings")]

let featureNames = [
    "MapFeature", "NavigationFeature", "ReportsFeature", "MeetsFeature", "ConvoyFeature",
    "MessagingFeature", "TeamsFeature", "VoiceFeature", "FeedFeature", "ShowdownFeature",
    "GarageFeature", "ModSimFeature", "RaceFeature", "MarketFeature", "SpotsFeature",
    "RoadsFeature", "ProgressFeature", "OnboardingFeature", "SettingsFeature", "PushKitBridge",
    "GuidesFeature", "Shop3DFeature", "DriveFeature",
]

let infrastructure: [Target] = [
    // Layer 0
    .target(name: "Core", resources: [.process("Resources/Localizable.xcstrings")]),
    .target(name: "WireProtocol", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")]),
    // Layer 1
    // Resources: the embedded B612 Mono readout face and its licence (W0-D).
    .target(name: "DesignSystem", resources: [.copy("Resources/Fonts"), .process("Resources/Localizable.xcstrings")]),
    .target(name: "Backend", dependencies: ["Core", .product(name: "Supabase", package: "supabase-swift")]),
    .target(name: "GatewayAPI", dependencies: ["Core"]),
    .target(name: "RealtimeClient", dependencies: ["Core", "WireProtocol"]),
    .target(name: "LocationKit", dependencies: ["Core"]),
    // GRDB.swift (plan 4.4) is added here by W1-6 together with the catalog reader.
    .target(name: "VehicleCatalog", dependencies: ["Core", "DesignSystem"], resources: [.process("Resources/Localizable.xcstrings")]),
    .target(name: "PerformanceModel", dependencies: ["Core"]),
    .target(name: "EngineAudio", dependencies: ["Core", "PerformanceModel"]),
    .target(name: "SafetyKit", dependencies: ["Core", "DesignSystem"], resources: [.process("Resources/Localizable.xcstrings")]),
]

// LiveKit client-sdk-swift (plan 4.4) goes to VoiceFeature only: it ships a large WebRTC binary.
let features: [Target] = featureNames.map { name in
    name == "VoiceFeature"
        ? .target(name: name, dependencies: featureDependencies + [.product(name: "LiveKit", package: "client-sdk-swift")],
                  resources: stringCatalog)
        : .target(name: name, dependencies: featureDependencies, resources: stringCatalog)
}

// Layer 3
let shell: Target = .target(
    name: "AppShell",
    dependencies: ["Core", "DesignSystem"] + featureNames.map { Target.Dependency(stringLiteral: $0) },
    resources: stringCatalog
)

let allTargets = infrastructure + features + [shell]

// Unit tests (PRD 7.5): a module gets a test target when `Tests/<Module>Tests` exists, so test
// agents add a folder, not a manifest edit. Swift Testing only; `make test-ios` runs them.
let testTargets: [Target] = allTargets.map(\.name).compactMap { name in
    guard FileManager.default.fileExists(atPath: Context.packageDirectory + "/Tests/\(name)Tests") else { return nil }
    let deps: [Target.Dependency] = name == "Core" ? ["Core"] : [.byName(name: name), "Core"]
    return .testTarget(name: "\(name)Tests", dependencies: deps)
}

let package = Package(
    name: "WaypointsKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "WaypointsKit", targets: allTargets.map(\.name)),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
        .package(url: "https://github.com/supabase/supabase-swift.git", from: "2.55.0"),
        .package(url: "https://github.com/livekit/client-sdk-swift.git", exact: "2.19.0"),
    ],
    targets: allTargets + testTargets,
    swiftLanguageModes: [.v6]
)
