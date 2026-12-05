import Core
import DesignSystem
import SwiftUI

/// The Market tab (plan 10.6 K1–K4) and route `listing`.
public enum MarketFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerTab(.market) { AnyView(Browse(env: env)) }
        registry.registerRoute(.listing, presentation: .push(tab: .market)) { route in
            guard case let .listing(id) = route else { return nil }
            return AnyView(ListingScreen(env: env, id: id))
        }
        #if DEBUG
        registry.registerDebugScreen("market/cars") { AnyView(NavigationStack { Browse(env: env, kind: .car) }) }
        registry.registerDebugScreen("market/wanted") { AnyView(NavigationStack { Browse(env: env, kind: .wanted) }) }
        registry.registerDebugScreen("market/yours") { AnyView(NavigationStack { Yours(env: env) }) }
        registry.registerDebugScreen("market/new") { AnyView(ListSomething(env: env)) }
        registry.registerDebugScreen("listing/part") { AnyView(NavigationStack { DebugPartListing(env: env) }) }
        #endif
    }
}

#if DEBUG
/// `waypoints://debug/listing/part`: K2 for someone else's live part ("Message seller", "Make an offer").
private struct DebugPartListing: View {
    let env: AppEnvironment
    @State private var id: ListingID?

    var body: some View {
        Group {
            if let id { ListingScreen(env: env, id: id) } else { Color.asphalt.ignoresSafeArea() }
        }
        .task {
            let me = await env.auth.currentSession()?.userID
            id = try? await env.market.listings(ListingFilter(kind: .part), after: nil, limit: 20).items.first { $0.sellerID != me }?.id
        }
    }
}
#endif

extension ListingCategory {
    /// MKT-7 part categories, in the PRD's order.
    var title: LocalizedStringKey {
        switch self {
        case .wheelsTires: "Wheels and tires"
        case .exhaust: "Exhaust"
        case .intakeFuel: "Intake and fuel"
        case .forcedInduction: "Forced induction"
        case .engine: "Engine"
        case .drivetrain: "Drivetrain"
        case .suspension: "Suspension"
        case .brakes: "Brakes"
        case .exteriorAero: "Exterior and aero"
        case .interior: "Interior"
        case .lighting: "Lighting"
        case .electronicsTuning: "Electronics and tuning"
        case .tools: "Tools"
        case .apparel: "Apparel"
        case .other: "Other"
        }
    }
}

/// A row that opens the list of part categories (plan 9.9: chips only for five or fewer).
struct CategoryPicker: View {
    @Binding var selection: ListingCategory?
    let noneTitle: LocalizedStringKey

    var body: some View {
        Menu {
            Button { selection = nil } label: { Text(noneTitle, bundle: .module) }
            ForEach(ListingCategory.allCases, id: \.self) { c in Button { selection = c } label: { Text(c.title, bundle: .module) } }
        } label: {
            Row(Text("Category", bundle: .module), showsDivider: false, trailing: {
                HStack(spacing: Space.s4) {
                    Text(selection?.title ?? noneTitle, bundle: .module).typeStyle(.sub)
                    Disclosure()
                }
            })
        }
        .buttonStyle(RowButtonStyle())
    }
}
