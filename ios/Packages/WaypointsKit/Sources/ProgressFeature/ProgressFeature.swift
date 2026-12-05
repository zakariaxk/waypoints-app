import Core
import DesignSystem
import SwiftUI

/// Earned marker icons and trails (plan 9.8). Shows a newly earned unlock in the map sheet with
/// the `win` moment and lets the user put it on straight away. Locked icons with exact progress
/// live in the marker picker (M10).
public enum ProgressFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerMapSheetSection(UnlockSection(env: env))
    }

    /// The earned key to announce, if any, and the seen list to store (comma-separated keys).
    /// On first run everything earned so far counts as seen, so nothing old is "new".
    static func announce(earned: [String], seenRaw: String) -> (key: String?, seenRaw: String) {
        if seenRaw.isEmpty { return (nil, (["-"] + earned).joined(separator: ",")) }
        let seen = Set(seenRaw.split(separator: ",").map(String.init))
        return (earned.first { !seen.contains($0) && Unlock.byKey[$0] != nil }, seenRaw)
    }

    static func seen(_ raw: String, adding key: String) -> String {
        raw.isEmpty ? key : raw + "," + key
    }
}

struct UnlockSection: MapSheetSection {
    let env: AppEnvironment
    var id: String { "unlocks" }
    var order: Int { 1 }
    @MainActor func view(region: MapRegion) -> AnyView { AnyView(UnlockView(env: env)) }
}

struct UnlockView: View {
    let env: AppEnvironment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("progress.seen") private var seenRaw = ""
    @State private var fresh: Unlock?
    @State private var shown = false
    @State private var failed = false

    var body: some View {
        Group {
            if let f = fresh {
                HStack(spacing: Space.s12) {
                    if !f.trail {
                        SilhouetteIcon(f.name, paint: .sodium).frame(width: Size.Marker.friend, height: Size.Marker.friend)
                            .scaleEffect(shown || reduceMotion ? 1 : 0.4)
                            .opacity(shown ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        (f.trail ? Text("New trail", bundle: .module) : Text("New icon", bundle: .module)).typeStyle(.label).foregroundStyle(Color.sodium)
                        Text(verbatim: MapIconSet.title(f.name)).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
                        if failed {
                            Text("Couldn't change your marker. Try again.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.brake)
                        }
                    }
                    Spacer()
                    QuietButton("Use it", bundle: .module) {
                        let update = f.trail ? ProfileUpdate(markerTrail: f.name) : ProfileUpdate(markerIcon: f.name)
                        Task {
                            do {
                                try await env.profiles.updateMyProfile(update)
                                dismiss(f.key)
                            } catch {
                                failed = true
                            }
                        }
                    }
                    IconButton(Symbol.close, label: "Dismiss", bundle: .module) { dismiss(f.key) }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.s8)
                .onAppear { withMotion(.win, reduceMotion: reduceMotion) { shown = true } }
            }
        }
        .task {
            guard let progress = try? await env.progress.myProgress() else { return }
            let result = ProgressFeature.announce(earned: progress.filter { $0.earnedAt != nil }.map(\.key), seenRaw: seenRaw)
            seenRaw = result.seenRaw
            if let key = result.key { fresh = Unlock.byKey[key] }
        }
    }

    private func dismiss(_ key: String) {
        seenRaw = ProgressFeature.seen(seenRaw, adding: key)
        fresh = nil
    }
}
