import Core
import DesignSystem
import SwiftUI

// MARK: K1 Browse

struct Browse: View {
    let env: AppEnvironment
    @State private var query = ""
    @State private var kind: ListingKind
    @State private var fitsCar: Car?
    @State private var cars: [Car] = []
    @State private var listings: [Listing] = []
    @State private var next: PageCursor?
    @State private var loading = false
    @State private var failed = false
    @State private var listing = false
    @State private var yours = false
    @State private var showFilter = false
    @State private var minPrice = ""
    @State private var maxPrice = ""
    @State private var conditions: Set<ListingCondition> = []
    @State private var category: ListingCategory?
    /// Distance in the locale's unit (5, 25, 50, 100), nil for any (MKT-1).
    @State private var within: Int?
    @State private var here: Coordinate?
    /// SAFE-3: listings and sellers the user has reported stay hidden for them.
    @State private var reported: Set<ContentRef> = []
    /// The kind's stamp as it was before the current results loaded; nil marks nothing (MKT-10).
    @State private var lastSeen: Date?

    init(env: AppEnvironment, kind: ListingKind = .part) {
        self.env = env
        _kind = State(initialValue: kind)
    }

    private func isNew(_ l: Listing) -> Bool { NewSince.isNew(l, since: lastSeen) }

    private var newCount: Int { listings.count(where: isNew) }

    /// The same tag look as the compose sheet's Cover mark.
    private var newMark: some View {
        Text("New", bundle: .module).typeStyle(.label).foregroundStyle(Color.sodium)
            .padding(Space.s4).background(Color.asphalt, in: RoundedRectangle(cornerRadius: Radius.r6))
    }

    private var filter: ListingFilter {
        .browse(kind: kind, query: query, fitsCar: fitsCar, within: within, here: here, category: category,
                minPrice: minPrice, maxPrice: maxPrice, conditions: conditions)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s12) {
                Field("Search", text: $query, prompt: "Search parts and cars", bundle: .module)
                HStack {
                    SegmentedSwitch(selection: $kind, options: [(.part, "Parts"), (.car, "Cars"), (.wanted, "Wanted")], bundle: .module)
                        .fixedSize()
                    Spacer(minLength: Space.s8)
                    IconButton("line.3.horizontal.decrease", label: "Filter", bundle: .module) { showFilter = true }
                }
                if kind != .car, !cars.isEmpty {
                    Menu {
                        ForEach(cars) { c in Button { fitsCar = c } label: { Text(verbatim: c.shortLabel) } }
                        Button { fitsCar = nil } label: { Text("Clear", bundle: .module) }
                    } label: {
                        Group {
                            if let c = fitsCar {
                                Text("Fits: \(c.shortLabel)", bundle: .module)
                            } else {
                                Text("Fits: any car", bundle: .module)
                            }
                        }
                        .typeStyle(.sub).foregroundStyle(Color.sodium).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: Size.hitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
                if failed {
                    ErrorState(Text("Couldn't load the market.", bundle: .module)) { Task { await load(more: false) } }
                } else if loading && listings.isEmpty {
                    SkeletonBlock(height: Size.row * 3, cornerRadius: Radius.r12)
                } else if listings.isEmpty && !loading && next == nil {
                    if let c = fitsCar, kind != .car {
                        Group {
                            if kind == .wanted {
                                Text("Nobody is looking for \(c.shortLabel) parts yet.", bundle: .module)
                            } else {
                                Text("Nothing listed for a \(c.shortLabel) yet.", bundle: .module)
                            }
                        }
                        .typeStyle(.body).foregroundStyle(Color.dust)
                        QuietButton("Search all cars", bundle: .module) { fitsCar = nil }
                    } else if kind == .wanted {
                        EmptyState("Nobody has posted a wanted ad yet.", actionTitle: "Post what you want", bundle: .module) { listing = true }
                    } else {
                        EmptyState("Nothing for sale near you yet.", actionTitle: "List something", bundle: .module) { listing = true }
                    }
                }
                if newCount > 0, let lastSeen {
                    Text("\(newCount) new since \(lastSeen.formatted(.dateTime.weekday(.wide)))", bundle: .module)
                        .typeStyle(.foot).foregroundStyle(Color.sodium)
                }
                if kind == .part {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s12), GridItem(.flexible())], spacing: Space.s16) {
                        ForEach(listings) { l in card(l) }
                    }
                } else if kind == .car {
                    ForEach(listings) { l in carRow(l) }
                } else {
                    ForEach(listings) { l in wantedRow(l) }
                }
                if next != nil {
                    Color.clear.frame(height: Space.s2).onAppear { Task { await load(more: true) } }
                }
            }
            .padding(Space.margin)
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Market", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { IconButton("tray", label: "Yours", bundle: .module) { yours = true } }
            ToolbarItem(placement: .topBarTrailing) { IconButton(Symbol.add, label: "List something", bundle: .module) { listing = true } }
        }
        .sheet(isPresented: $listing, onDismiss: { Task { await load(more: false) } }) { ListSomething(env: env, initialKind: kind) }
        .navigationDestination(isPresented: $yours) { Yours(env: env) }
        .sheet(isPresented: $showFilter) {
            BrowseFilter(kind: kind, minPrice: $minPrice, maxPrice: $maxPrice, conditions: $conditions, category: $category,
                         within: $within, here: $here)
                .presentationDetents([.medium])
        }
        .task {
            here = Coarse.here()
            if let me = await env.auth.currentSession()?.userID {
                cars = (try? await env.garage.cars(of: me)) ?? []
                if fitsCar == nil { fitsCar = cars.first }
            }
        }
        .task(id: filter) {
            try? await Task.sleep(for: .milliseconds(250))
            await load(more: false)
        }
        .refreshable { await load(more: false) }
    }

    private func load(more: Bool) async {
        if more && loading { return }
        let asked = filter
        let prior = more ? lastSeen : NewSince.stamp(for: asked.kind ?? .part)
        loading = true
        do {
            if !more { reported = (try? await env.safety.reportedTargets()) ?? [] }
            let hidden = reported
            let page = try await env.market.listings(asked, after: more ? next : nil, limit: 20)
            loading = false
            guard asked == filter else { return }
            let seen = Set(listings.map(\.id))
            listings = (more ? listings : []) + page.items.filter { !seen.contains($0.id)
                && !hidden.hides($0) }
            next = page.next
            failed = false
            if !more {
                lastSeen = prior
                if let newest = page.items.map(\.createdAt).max() { NewSince.mark(newest, for: kind) }
            }
        } catch {
            loading = false
            guard asked == filter, !more, !(error is CancellationError) else { return }
            listings = []
            next = nil
            failed = true
        }
    }

    private func photo(_ l: Listing) -> URL? { l.photos.first.map { env.media.publicURL(bucket: .listings, path: $0.path) } }

    private func card(_ l: Listing) -> some View {
        Button { env.router.open(.listing(l.id)) } label: {
            // PLAN 9.4: the market grid is the one list of cards; the photo's r12 sits concentric in the r20 card.
            VStack(alignment: .leading, spacing: Space.s4) {
                MediaView(url: photo(l), aspectRatio: 1, cornerRadius: Radius.r12, label: Text(verbatim: l.title))
                    .allowsHitTesting(false)
                    .overlay(alignment: .topLeading) { if isNew(l) { newMark.padding(Space.s4) } }
                    .padding(.bottom, Space.s4)
                Text(verbatim: l.title).typeStyle(.sub).foregroundStyle(Color.chalk).multilineTextAlignment(.leading).lineLimit(2)
                Text(readout: Format.money(cents: l.priceCents), token: .readoutM).foregroundStyle(Color.chalk)
                Text(verbatim: l.region).typeStyle(.foot).foregroundStyle(Color.dust).lineLimit(1)
            }
            .padding(Space.s8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.r20, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }

    private func wantedRow(_ l: Listing) -> some View {
        Button { env.router.open(.listing(l.id)) } label: {
            Row(Text(verbatim: l.title), subtitle: Text("Budget \(Format.money(cents: l.priceCents)) · \(l.region)", bundle: .module), trailing: {
                HStack(spacing: Space.s8) {
                    if isNew(l) { newMark }
                    Disclosure()
                }
            })
                .padding(.horizontal, -Space.margin)
        }
        .buttonStyle(RowButtonStyle())
    }

    private func carRow(_ l: Listing) -> some View {
        Button { env.router.open(.listing(l.id)) } label: {
            VStack(alignment: .leading, spacing: Space.s4) {
                MediaView(url: photo(l), aspectRatio: 16.0 / 9.0, cornerRadius: Radius.r12, label: Text(verbatim: l.title))
                    .allowsHitTesting(false)
                    .overlay(alignment: .topLeading) { if isNew(l) { newMark.padding(Space.s4) } }
                    .padding(.bottom, Space.s4)
                Text(verbatim: l.title).typeStyle(.bodyStrong).foregroundStyle(Color.chalk).multilineTextAlignment(.leading)
                Text(readout: Format.money(cents: l.priceCents), token: .readoutM).foregroundStyle(Color.chalk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// K1's filter sheet: price, part category, condition, and distance (MKT-1).
struct BrowseFilter: View {
    let kind: ListingKind
    @Binding var minPrice: String
    @Binding var maxPrice: String
    @Binding var conditions: Set<ListingCondition>
    @Binding var category: ListingCategory?
    @Binding var within: Int?
    @Binding var here: Coordinate?

    var body: some View {
        Sheet(Text("Filter", bundle: .module)) {
            VStack(alignment: .leading, spacing: Space.s16) {
                HStack(spacing: Space.s12) {
                    Field(kind == .wanted ? "Min budget" : "Min price", text: $minPrice, prompt: "$", bundle: .module).keyboardType(.numberPad)
                    Field(kind == .wanted ? "Max budget" : "Max price", text: $maxPrice, prompt: "$", bundle: .module).keyboardType(.numberPad)
                }
                if kind != .car {
                    CategoryPicker(selection: $category, noneTitle: "All parts").padding(.horizontal, -Space.margin)
                }
                Text("Condition", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                HStack(spacing: Space.s8) {
                    ForEach([(ListingCondition.new, LocalizedStringKey("New")), (.used, "Used"), (.forParts, "For parts")], id: \.0) { c, t in
                        Chip(t, bundle: .module, isSelected: conditions.contains(c)) {
                            if conditions.contains(c) { conditions.remove(c) } else { conditions.insert(c) }
                        }
                    }
                }
                Text("Distance", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                HStack(spacing: Space.s8) {
                    ForEach(Units.choices, id: \.self) { n in
                        Chip("\(n) \(Units.name)", bundle: .module, isSelected: within == n) { within = within == n ? nil : n }
                            .disabled(here == nil)
                    }
                    Chip("Any", bundle: .module, isSelected: within == nil) { within = nil }
                }
                if here == nil || within != nil {
                    Group {
                        if here == nil {
                            Text("Turn on location to filter by distance.", bundle: .module)
                        } else {
                            Text("Distance is approximate.", bundle: .module)
                        }
                    }
                    .typeStyle(.foot).foregroundStyle(Color.dust)
                }
                QuietButton("Clear", bundle: .module) { minPrice = ""; maxPrice = ""; conditions = []; category = nil; within = nil }
            }
            .padding(Space.margin)
            .task { if here == nil { here = Coarse.here() } }
        }
    }
}
