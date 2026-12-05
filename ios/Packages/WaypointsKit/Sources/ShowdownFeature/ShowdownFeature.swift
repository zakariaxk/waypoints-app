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
}

// MARK: F4

struct ShowdownView: View {
    let env: AppEnvironment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cls: ShowdownClass = .street
    @State private var pair: ShowdownPair?
    @State private var loading = true
    @State private var failed = false
    @State private var winner: CarID?
    @State private var movement: String?
    @State private var drag: CGFloat = 0
    @State private var thud = 0
    @State private var set = 0
    @State private var showRankings = false
    @State private var entryCounts: [CarID: Int] = [:]
    @State private var toast: ToastMessage?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s8) {
                ForEach(ShowdownClass.allCases, id: \.self) { c in
                    Chip(c.title, isSelected: cls == c) { cls = c; Task { await next() } }
                }
                Spacer()
                IconButton("list.number", label: "Rankings") { showRankings = true }
            }
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.s8)
            if let pair {
                GeometryReader { geo in
                    let height = (geo.size.height - Space.s2) / 2
                    VStack(spacing: Space.s2) {
                        half(pair.left, top: true, width: geo.size.width, height: height)
                        half(pair.right, top: false, width: geo.size.width, height: height)
                    }
                }
            } else if loading {
                SkeletonBlock(height: Size.row * 6).padding(Space.margin)
                Spacer()
            } else if failed {
                ErrorState(Text("Couldn't load the next pair.", bundle: .module)) { Task { await next() } }
            } else {
                Spacer()
                EmptyState("You've judged every pair in \(cls.rawValue.capitalized). Try another class.", actionTitle: "Next class") {
                    let all = ShowdownClass.allCases
                    cls = all[((all.firstIndex(of: cls) ?? 0) + 1) % all.count]
                    Task { await next() }
                }
                Spacer()
            }
            if pair != nil {
                QuietButton("Skip") { Task { await next() } }.padding(.bottom, Space.s8)
            }
        }
        .background(Color.asphalt)
        .haptic(.thud, trigger: thud)
        .haptic(.set, trigger: set)
        .toast($toast)
        .navigationDestination(isPresented: $showRankings) { RankingsView(env: env, cls: cls) }
        .task { if pair == nil { await next() } }
    }

    private func half(_ c: ShowdownContender, top: Bool, width: CGFloat, height: CGFloat) -> some View {
        let isWinner = winner == c.car.id
        let hidden = winner != nil && !isWinner
        let paint = c.car.colorHex.flatMap { Color(paintHex: $0) } ?? .dust
        let est = VehicleSpec.from(variant: nil, car: c.car).map { estimate(base: $0, mods: c.car.mods.compactMap(ModCatalog.mod)) }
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
                    if let est { Readout(Format.range(est.hp), label: "est. hp", token: .readoutS) }
                    Readout((entryCounts[c.car.id] ?? 0).formatted(.number), label: "build entries", token: .readoutS)
                }
                if isWinner, let movement { Text(verbatim: movement).typeStyle(.readoutM).foregroundStyle(Color.go) }
            }
            .padding(Space.s12)
            .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r12))
            .padding(Space.s12)
        }
        .frame(height: hidden ? 0 : (isWinner ? height * 2 : height))
        .opacity(hidden ? 0 : 1)
        .offset(y: winner == nil ? (top ? max(0, drag) : min(0, drag)) : 0)
        .contentShape(Rectangle())
        .onTapGesture { pick(c) }
        .gesture(DragGesture()
            .onChanged { v in
                let past = abs(drag) > Size.row
                drag = v.translation.height
                if !past && abs(drag) > Size.row { set += 1 }
            }
            .onEnded { v in
                let toward = top ? v.translation.height > Size.row : v.translation.height < -Size.row
                drag = 0
                if toward { pick(c) }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isWinner ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text("Pick \(c.car.fullLabel)", bundle: .module))
        .accessibilityValue(Text(verbatim: "@\(c.owner.handle)"))
        .accessibilityHidden(hidden)
        .accessibilityAction { pick(c) }
        .accessibilityAction(named: Text("Open car", bundle: .module)) { env.router.open(.car(c.car.id)) }
    }

    private func pick(_ c: ShowdownContender) {
        guard let pair, winner == nil else { return }
        let loser = pair.left.car.id == c.car.id ? pair.right : pair.left
        thud += 1
        withMotion(.win, reduceMotion: reduceMotion) { winner = c.car.id }
        Task {
            // Snapshot the class: a chip tap mid-flight would otherwise rank the wrong one.
            let votedClass = cls
            let before = (try? await env.showdown.rankings(in: votedClass, period: .allTime, limit: 100))?.firstIndex { $0.car.id == c.car.id }
            do {
                try await env.showdown.vote(winner: c.car.id, loser: loser.car.id)
            } catch {
                toast = ToastMessage(Text("Couldn't save your pick. Try again.", bundle: .module))
            }
            let after = (try? await env.showdown.rankings(in: votedClass, period: .allTime, limit: 100))?.firstIndex { $0.car.id == c.car.id }
            if let after, cls == votedClass {
                // Unranked before isn't "moved up by 100": only show a delta when it was ranked.
                let moved = before.map { $0 - after }
                movement = moved != nil && moved! > 0
                    ? String(localized: "▲ \(moved!) in \(votedClass.rawValue.capitalized)", bundle: .module)
                    : String(localized: "#\(after + 1) in \(votedClass.rawValue.capitalized)", bundle: .module)
            }
            try? await Task.sleep(for: .seconds(Timing.winHold))
            if winner == c.car.id { await next() }
        }
    }

    /// SAFE-3: a contender whose car or owner the user reported.
    private func hidden(_ c: ShowdownContender, in reported: Set<ContentRef>) -> Bool {
        reported.contains(ContentRef(kind: .car, id: c.car.id.description))
            || reported.contains(ContentRef(kind: .user, id: c.owner.userID.description))
    }

    private func next() async {
        let asked = cls
        loading = true
        winner = nil
        movement = nil
        let reported = (try? await env.safety.reportedTargets()) ?? []
        do {
            var found: ShowdownPair?
            // Skip pairs with a reported car or owner; a few tries, then the class reads as done.
            for _ in 0..<5 {
                guard let p = try await env.showdown.nextPair(in: asked) else { break }
                if !hidden(p.left, in: reported), !hidden(p.right, in: reported) { found = p; break }
            }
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
        }
    }
}

// MARK: F5

struct RankingsView: View {
    let env: AppEnvironment
    @State var cls: ShowdownClass
    @State private var period: RankingPeriod = .week
    @State private var list: [ShowdownContender] = []
    @State private var me: UserID?
    @State private var loading = true
    @State private var failed = false
    @State private var reload = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SegmentedSwitch(selection: $period, options: [(.week, "This week"), (.allTime, "All time")]).padding(.horizontal, Space.margin)
                HStack(spacing: Space.s8) {
                    ForEach(ShowdownClass.allCases, id: \.self) { c in Chip(c.title, isSelected: cls == c) { cls = c } }
                }
                .padding(Space.margin)
                let mine = list.enumerated().filter { $0.element.owner.userID == me }
                if !mine.isEmpty {
                    SectionLabel("YOURS")
                    ForEach(mine, id: \.element.car.id) { i, c in row(i, c) }
                    SectionLabel("ALL")
                }
                ForEach(Array(list.enumerated()), id: \.element.car.id) { i, c in row(i, c) }
                if list.isEmpty {
                    if loading {
                        SkeletonRow()
                    } else if failed {
                        ErrorState(Text("Couldn't load the rankings. Check your connection and try again.", bundle: .module)) { reload += 1 }
                            .padding(.horizontal, Space.margin)
                    } else {
                        Text("No cars are ranked here yet.", bundle: .module)
                            .typeStyle(.body).foregroundStyle(Color.dust).padding(.horizontal, Space.margin)
                    }
                }
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle("Rankings")
        .task(id: "\(cls)\(period)\(reload)") {
            loading = true
            me = await env.auth.currentSession()?.userID
            let found = try? await env.showdown.rankings(in: cls, period: period, limit: 50)
            guard !Task.isCancelled else { return }
            // SAFE-3: cars and owners the user reported stay hidden for them.
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            list = (found ?? []).filter {
                !hidden.contains(ContentRef(kind: .car, id: $0.car.id.description))
                    && !hidden.contains(ContentRef(kind: .user, id: $0.owner.userID.description))
            }
            failed = found == nil
            loading = false
        }
    }

    private func row(_ i: Int, _ c: ShowdownContender) -> some View {
        Button { env.router.open(.car(c.car.id)) } label: {
            Row(Text(verbatim: c.car.shortLabel), subtitle: Text(verbatim: "@\(c.owner.handle)"), leading: {
                HStack(spacing: Space.s8) {
                    Text(verbatim: "\(i + 1)").typeStyle(.readoutM).foregroundStyle(Color.chalk).frame(minWidth: Space.s24)
                    MediaView(url: c.photos.first.map { env.media.publicURL(bucket: .cars, path: $0.path) }, aspectRatio: 1,
                              cornerRadius: Radius.r6, label: Text(verbatim: c.car.shortLabel))
                        .frame(width: Size.hitTarget, height: Size.hitTarget)
                        .allowsHitTesting(false)
                }
            }, trailing: { Text(readout: c.entry.rating.formatted(.number), token: .readoutS)
                .accessibilityLabel(Text("\(c.entry.rating.formatted(.number)) rating", bundle: .module)) })
        }
        .buttonStyle(RowButtonStyle())
    }
}
