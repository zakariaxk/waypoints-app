import Core
import DesignSystem
import PerformanceModel
import SwiftUI

/// Showdown (plan 10.5 F4, F5), registered as a mode inside Feed.
public enum ShowdownFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerFeedMode(ShowdownMode(env: env))
        #if DEBUG
        registry.registerDebugScreen("showdown") { AnyView(NavigationStack { ShowdownView(env: env) }) }
        registry.registerDebugScreen("rankings") { AnyView(NavigationStack { RankingsView(env: env, cls: .street) }) }
        #endif
    }
}

struct ShowdownMode: FeedMode {
    let env: AppEnvironment
    var id: String { "showdown" }
    var title: String { String(localized: "Showdown", bundle: .module) }
    var order: Int { 10 }
    @MainActor func view() -> AnyView { AnyView(NavigationStack { ShowdownView(env: env) }) }
}

extension ShowdownClass {
    var title: LocalizedStringKey {
        switch self { case .street: "Street"; case .built: "Built"; case .show: "Show"; case .classic: "Classic" }
    }

    var name: String {
        switch self {
        case .street: String(localized: "Street", bundle: .module)
        case .built: String(localized: "Built", bundle: .module)
        case .show: String(localized: "Show", bundle: .module)
        case .classic: String(localized: "Classic", bundle: .module)
        }
    }

    /// The class after this one, wrapping (the empty state's "Next class").
    var next: ShowdownClass {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

extension Set<ContentRef> {
    /// SAFE-3: a contender whose car or owner the user reported.
    func hides(_ c: ShowdownContender) -> Bool {
        contains(ContentRef(kind: .car, id: c.car.id.description)) || contains(.user(c.owner.userID))
    }
}

enum Showdown {
    /// F4's winner line in `readoutM`: "▲ 3 in Street" when it climbed from a ranked place,
    /// otherwise its rank. `before` and `after` are zero-based places; nil is unranked.
    static func movement(before: Int?, after: Int?, in cls: ShowdownClass) -> String? {
        guard let after else { return nil }
        if let before, before > after {
            return String(localized: "▲ \(before - after) in \(cls.name)", bundle: .module)
        }
        return String(localized: "#\(after + 1) in \(cls.name)", bundle: .module)
    }

    static let tries = 5

    /// The car's hp range from its catalog variant (if any), overrides, and mods; nil when unknown.
    static func estimatedHP(of car: Car, env: AppEnvironment) async -> ClosedRange<Double>? {
        var variant: CatalogVariant?
        if let id = car.catalogVariantID { variant = try? await env.catalog.variant(id) }
        return VehicleSpec.from(variant: variant, car: car).map { estimate(base: $0, mods: car.mods.compactMap(ModCatalog.mod)).hp }
    }

    /// The next pair with no reported car or owner. A few tries, then the class reads as done.
    static func nextPair(env: AppEnvironment, in cls: ShowdownClass) async throws -> ShowdownPair? {
        let reported = (try? await env.safety.reportedTargets()) ?? []
        for _ in 0..<tries {
            guard let p = try await env.showdown.nextPair(in: cls) else { return nil }
            if !reported.hides(p.left), !reported.hides(p.right) { return p }
        }
        return nil
    }

    /// F5 rows: each visible contender with its real place, so hiding a reported car does
    /// not renumber the others.
    static func ranked(_ list: [ShowdownContender], hiding reported: Set<ContentRef>) -> [(rank: Int, contender: ShowdownContender)] {
        list.enumerated().filter { !reported.hides($0.element) }.map { (rank: $0.offset + 1, contender: $0.element) }
    }
}

// MARK: F4

/// F4's state: the class, the pair on screen, and the pick in flight.
@MainActor
@Observable
final class ShowdownModel {
    let env: AppEnvironment
    var cls: ShowdownClass = .street
    var pair: ShowdownPair?
    var loading = true
    var failed = false
    var winner: CarID?
    var movement: String?
    var thud = 0
    var entryCounts: [CarID: Int] = [:]
    /// "est. hp" per contender, from its catalog variant and mods (F4).
    var estimates: [CarID: ClosedRange<Double>] = [:]
    var toast: ToastMessage?

    init(env: AppEnvironment) { self.env = env }

    /// Votes for `c`, shows how it moved in its class, then loads the next pair. Returns the task.
    @discardableResult
    func pick(_ c: ShowdownContender, reduceMotion: Bool = false) -> Task<Void, Never>? {
        guard let pair, winner == nil else { return nil }
        let loser = pair.left.car.id == c.car.id ? pair.right : pair.left
        thud += 1
        withMotion(.win, reduceMotion: reduceMotion) { winner = c.car.id }
        // Snapshot the class: a chip tap mid-flight would otherwise rank the wrong one.
        let votedClass = cls
        return Task {
            let before = (try? await env.showdown.rankings(in: votedClass, period: .allTime, limit: 100))?.firstIndex { $0.car.id == c.car.id }
            do {
                try await env.showdown.vote(winner: c.car.id, loser: loser.car.id)
            } catch {
                toast = ToastMessage(Text("Couldn't save your pick. Try again.", bundle: .module))
            }
            let after = (try? await env.showdown.rankings(in: votedClass, period: .allTime, limit: 100))?.firstIndex { $0.car.id == c.car.id }
            if cls == votedClass { movement = Showdown.movement(before: before, after: after, in: votedClass) }
            try? await Task.sleep(for: .seconds(Timing.winHold))
            if winner == c.car.id { await next() }
        }
    }

    func choose(_ c: ShowdownClass) async {
        cls = c
        await next()
    }

    func next() async {
        let asked = cls
        loading = true
        winner = nil
        movement = nil
        do {
            let found = try await Showdown.nextPair(env: env, in: asked)
            guard asked == cls else { return }
            pair = found
            failed = false
        } catch {
            guard asked == cls else { return }
            pair = nil
            failed = true
        }
        loading = false
        for c in [pair?.left, pair?.right].compactMap({ $0 }) where entryCounts[c.car.id] == nil {
            entryCounts[c.car.id] = (try? await env.garage.buildEntries(of: c.car.id))?.count
            estimates[c.car.id] = await Showdown.estimatedHP(of: c.car, env: env)
        }
    }
}

struct ShowdownView: View {
    let env: AppEnvironment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: ShowdownModel
    @State private var drag: CGFloat = 0
    @State private var set = 0
    @State private var showRankings = false

    init(env: AppEnvironment) {
        self.env = env
        _model = State(initialValue: ShowdownModel(env: env))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s8) {
                ForEach(ShowdownClass.allCases, id: \.self) { c in
                    Chip(c.title, bundle: .module, isSelected: model.cls == c) { Task { await model.choose(c) } }
                }
                Spacer()
                IconButton("list.number", label: "Rankings", bundle: .module) { showRankings = true }
            }
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.s8)
            if let pair = model.pair {
                GeometryReader { geo in
                    let height = (geo.size.height - Space.s2) / 2
                    VStack(spacing: Space.s2) {
                        half(pair.left, top: true, width: geo.size.width, height: height)
                        half(pair.right, top: false, width: geo.size.width, height: height)
                    }
                }
            } else if model.loading {
                SkeletonBlock(height: Size.row * 6).padding(Space.margin)
                Spacer()
            } else if model.failed {
                ErrorState(Text("Couldn't load the next pair.", bundle: .module)) { Task { await model.next() } }
            } else {
                Spacer()
                EmptyState("You've judged every pair in \(model.cls.name). Try another class.", actionTitle: "Next class", bundle: .module) {
                    Task { await model.choose(model.cls.next) }
                }
                Spacer()
            }
            if model.pair != nil {
                QuietButton("Skip", bundle: .module) { Task { await model.next() } }.padding(.bottom, Space.s8)
            }
        }
        .background(Color.asphalt)
        .haptic(.thud, trigger: model.thud)
        .haptic(.set, trigger: set)
        .toast($model.toast)
        .navigationDestination(isPresented: $showRankings) { RankingsView(env: env, cls: model.cls) }
        .task { if model.pair == nil { await model.next() } }
    }

    private func half(_ c: ShowdownContender, top: Bool, width: CGFloat, height: CGFloat) -> some View {
        let isWinner = model.winner == c.car.id
        let hidden = model.winner != nil && !isWinner
        let paint = c.car.colorHex.flatMap { Color(paintHex: $0) } ?? .dust
        return ZStack(alignment: top ? .bottomLeading : .topLeading) {
            // Full-bleed at the half's own ratio; taps go to the half (pick), not to the photo viewer.
            MediaView(url: c.photos.first.map { env.media.publicURL(bucket: .cars, path: $0.path) },
                      aspectRatio: width / max(isWinner ? height * 2 : height, 1), cornerRadius: 0,
                      label: Text(verbatim: c.car.fullLabel))
                .frame(height: isWinner ? height * 2 : height)
                .clipped()
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: Space.s4) {
                Button { env.router.open(.car(c.car.id)) } label: { CarBadge(c.car.shortLabel, icon: c.owner.markerIcon, paint: paint) }
                Text(verbatim: "@\(c.owner.handle)").typeStyle(.foot).foregroundStyle(Color.chalk)
                HStack(spacing: Space.s16) {
                    if let hp = model.estimates[c.car.id] { Readout(Format.range(hp), label: "est. hp", bundle: .module, token: .readoutS) }
                    Readout((model.entryCounts[c.car.id] ?? 0).formatted(.number), label: "build entries", bundle: .module, token: .readoutS)
                }
                if isWinner, let movement = model.movement { Text(verbatim: movement).typeStyle(.readoutM).foregroundStyle(Color.go) }
            }
            .padding(Space.s12)
            .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r12))
            .padding(Space.s12)
        }
        .frame(height: hidden ? 0 : (isWinner ? height * 2 : height))
        .opacity(hidden ? 0 : 1)
        .offset(y: model.winner == nil ? (top ? max(0, drag) : min(0, drag)) : 0)
        .contentShape(Rectangle())
        .onTapGesture { model.pick(c, reduceMotion: reduceMotion) }
        .gesture(DragGesture()
            .onChanged { v in
                let past = abs(drag) > Size.row
                drag = v.translation.height
                if !past && abs(drag) > Size.row { set += 1 }
            }
            .onEnded { v in
                let toward = top ? v.translation.height > Size.row : v.translation.height < -Size.row
                drag = 0
                if toward { model.pick(c, reduceMotion: reduceMotion) }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isWinner ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text("Pick \(c.car.fullLabel)", bundle: .module))
        // The half reads as one control, so its readouts go in the value.
        .accessibilityValue(Text(verbatim: "@\(c.owner.handle), ")
            + (model.estimates[c.car.id].map { Text("est. \(Format.range($0)) hp, ", bundle: .module) } ?? Text(verbatim: ""))
            + Text("\(model.entryCounts[c.car.id] ?? 0) build entries", bundle: .module))
        .accessibilityHidden(hidden)
        .accessibilityAction { model.pick(c, reduceMotion: reduceMotion) }
        .accessibilityAction(named: Text("Open car", bundle: .module)) { env.router.open(.car(c.car.id)) }
    }
}
