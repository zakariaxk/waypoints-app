import Core
import DesignSystem
import SwiftUI

// Help requests (PRD HELP-1..7): "Ask for a hand" in the add menu, a map layer, a sheet
// section, the posting sheet, and the detail sheet. The gateway resolves names per viewer:
// friends and teammates see the requester's name and car, drivers nearby see
// "A driver needs a hand" when the requester opted in.

enum HelpText {
    static func name(_ k: HelpKind) -> String {
        switch k {
        case .flatTire: String(localized: "Flat tire", bundle: .module)
        case .jumpStart: String(localized: "Jump start", bundle: .module)
        case .outOfFuel: String(localized: "Out of fuel", bundle: .module)
        case .stuck: String(localized: "Stuck", bundle: .module)
        case .other: String(localized: "Something else", bundle: .module)
        }
    }

    static let anonymous = String(localized: "A driver needs a hand", bundle: .module)

    static func who(_ r: HelpRequest) -> String { r.isMine ? String(localized: "You", bundle: .module) : (r.displayName ?? anonymous) }

    /// SAFE-3: requests, and requests by people, the user reported stay hidden for them; their own
    /// request always stays so they can watch its status.
    static func visible(_ requests: [HelpRequest], hiding hidden: Set<ContentRef>) -> [HelpRequest] {
        requests.filter { r in
            r.isMine || (!hidden.contains(.help(r.id)) && r.requesterID.map { hidden.contains(.user($0)) } != true)
        }
    }

    /// The map sheet's order: yours first, then newest first.
    static func ordered(_ requests: [HelpRequest]) -> [HelpRequest] {
        requests.sorted { a, b in
            if a.isMine != b.isMine { return a.isMine }
            return a.createdAt > b.createdAt
        }
    }
}

extension MapGlyph {
    static let help = MapGlyph("report.help")
}

// MARK: Map plug-ins

struct HelpLayer: MapLayerProvider {
    let env: AppEnvironment
    var id: String { "help" }

    func items(in region: MapRegion) -> AsyncStream<[MapItem]> {
        AsyncStream { c in
            let task = Task {
                let requests = (try? await env.gateway.helpRequests(in: region)) ?? []
                let hidden = (try? await env.safety.reportedTargets()) ?? []
                c.yield(HelpText.visible(requests, hiding: hidden).map { r in
                    MapItem(id: r.id.description, coordinate: r.coordinate, glyph: .help, tint: .brake,
                            title: HelpText.who(r), priority: 10)
                })
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor func detail(for item: MapItem) -> AnyView? {
        HelpRequestID(string: item.id).map { AnyView(HelpDetail(env: env, requestID: $0)) }
    }
}

struct HelpSection: MapSheetSection {
    let env: AppEnvironment
    var id: String { "help" }
    var order: Int { 5 }
    @MainActor func view(region: MapRegion) -> AnyView { AnyView(HelpSectionView(env: env, region: region)) }
}

struct HelpSectionView: View {
    let env: AppEnvironment
    let region: MapRegion
    @State private var requests: [HelpRequest] = []
    @State private var reload = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !requests.isEmpty {
                SectionLabel("NEEDS A HAND", bundle: .module)
                ForEach(HelpText.ordered(requests)) { r in
                    Button { env.router.open(.help(r.id)) } label: {
                        Row(Text(verbatim: HelpText.who(r)),
                            subtitle: Text(verbatim: HelpText.name(r.kind)),
                            leading: { ReportBadge(kind: "help").accessibilityHidden(true) },
                            trailing: {
                                if r.responderCount > 0 {
                                    Text("\(r.responderCount) coming", bundle: .module).typeStyle(.readoutS)
                                } else {
                                    Disclosure()
                                }
                            })
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
        }
        .task(id: "\(region.hashValue)-\(reload)") {
            if let list = try? await env.gateway.helpRequests(in: region) {
                let hidden = (try? await env.safety.reportedTargets()) ?? []
                requests = HelpText.visible(list, hiding: hidden)
            }
        }
        .task {
            for await event in await env.realtime.events() {
                if case let .mapEvent(e) = event, e.kind == .help { reload += 1 }
            }
        }
    }
}

struct HelpAction: MapAction {
    var id: String { "help" }
    var title: String { String(localized: "Ask for a hand", bundle: .module) }
    var symbol: String { "report.help" }
    var order: Int { 15 }
    @MainActor func perform(at coordinate: Coordinate, router: any Router) { router.open(.askForHelp(coordinate)) }
}

// MARK: Posting

struct AskForHelp: View {
    let env: AppEnvironment
    /// Where the menu was opened; replaced by your own position when a fix arrives (HELP-1).
    let fallback: Coordinate
    @Environment(\.dismiss) private var dismiss
    @State private var kind: HelpKind?
    @State private var note = ""
    @State private var showNearby = false
    @State private var point: Coordinate?
    @State private var inHomeZone = false
    @State private var posting = false
    @State private var error: String?
    @State private var posted: HelpRequest?
    @State private var done = 0
    @State private var failed = 0

    init(env: AppEnvironment, fallback: Coordinate) {
        self.env = env
        self.fallback = fallback
    }

    var body: some View {
        if let posted {
            HelpDetail(env: env, requestID: posted.id, initial: posted)
                .padding(.top, Space.s24)
                .presentationDetents([.medium])
                .sheetChrome()
        } else {
            form
        }
    }

    private var form: some View {
        Sheet(Text("Ask for a hand", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    FlowChips(kinds: HelpKind.allCases, selected: $kind)
                    Field("Note", text: $note, prompt: "Optional", bundle: .module, limit: 120)
                    Row(Text("Also show drivers nearby", bundle: .module),
                        subtitle: Text("Without your name, as \"A driver needs a hand\"", bundle: .module),
                        showsDivider: false,
                        trailing: { Toggle("", isOn: $showNearby).labelsHidden().tint(.sodium) })
                        .padding(.horizontal, -Space.margin)
                    Text("This shares your exact spot with the people you pick until you clear it. For an emergency, call emergency services.", bundle: .module)
                        .typeStyle(.sub).foregroundStyle(Color.chalk)
                    if inHomeZone {
                        Text("You're inside a home zone. Home zones don't apply to a help request: the people you pick see this exact spot.", bundle: .module)
                            .typeStyle(.foot).foregroundStyle(Color.sodium)
                    }
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Ask for a hand", bundle: .module, isLoading: posting) { post() }
                        .disabled(kind == nil || posting || point == nil)
                }
                .padding(.horizontal, Space.margin)
                .padding(.bottom, Space.s24)
            }
        }
        .presentationDetents([.height(Size.row * 9), .large])
        .haptic(.done, trigger: done)
        .haptic(.fail, trigger: failed)
        .task { await locate() }
    }

    private func locate() async {
        let found = await Self.locate(env.location, fallback: fallback)
        point = found.0
        inHomeZone = found.inHomeZone
    }

    /// Your first fix within 3 s, else `fallback`, and whether it sits inside one of your home zones.
    static func locate(_ location: any LocationService, fallback: Coordinate) async -> (Coordinate, inHomeZone: Bool) {
        let fix: Coordinate? = await withTaskGroup(of: Coordinate?.self) { group in
            group.addTask {
                for await sample in await location.samples() { return sample.coordinate }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        let at = fix ?? fallback
        for await zones in await location.homeZones() {
            return (at, zones.contains { $0.center.distance(to: at) <= Double($0.radiusMeters) })
        }
        return (at, false)
    }

    private func post() {
        // The button stays disabled until `locate()` settles on a point: posting at the map's
        // centre would not be the "exact spot" the sheet disclosed.
        guard let kind, let point else { return }
        posting = true
        error = nil
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = HelpDraft(kind: kind, coordinate: point, note: trimmed.isEmpty ? nil : trimmed, showNearby: showNearby)
        Task {
            defer { posting = false }
            do {
                posted = try await env.gateway.postHelp(draft)
                done += 1
            } catch {
                self.error = Self.failure(error)
                failed += 1
            }
        }
    }

    /// The line under the button when posting fails.
    static func failure(_ error: any Error) -> String {
        switch error as? WaypointsError {
        case .conflict: String(localized: "You already have a request out. Clear it before asking again.", bundle: .module)
        case .rateLimited: String(localized: "That's a lot of requests. Try again later.", bundle: .module)
        default: String(localized: "Couldn't ask for a hand. Check your connection and try again.", bundle: .module)
        }
    }
}

/// The five kinds as chips, wrapped to the width.
private struct FlowChips: View {
    let kinds: [HelpKind]
    @Binding var selected: HelpKind?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s8) { chips }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.s8) { ForEach(kinds.prefix(3), id: \.self, content: chip) }
                HStack(spacing: Space.s8) { ForEach(kinds.dropFirst(3), id: \.self, content: chip) }
            }
        }
    }

    private var chips: some View { ForEach(kinds, id: \.self, content: chip) }

    private func chip(_ k: HelpKind) -> some View {
        Chip(verbatim: HelpText.name(k), isSelected: selected == k) { selected = k }
    }
}

// MARK: Detail

struct HelpDetail: View {
    let env: AppEnvironment
    let requestID: HelpRequestID
    let initial: HelpRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var request: HelpRequest?
    @State private var gone = false
    @State private var busy = false
    @State private var error: String?
    @State private var done = 0

    init(env: AppEnvironment, requestID: HelpRequestID, initial: HelpRequest? = nil) {
        self.env = env
        self.requestID = requestID
        self.initial = initial
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            if let r = request {
                content(r)
            } else if gone {
                Text("This request has ended.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
            } else if let error {
                Text(verbatim: error).typeStyle(.body).foregroundStyle(Color.dust)
            } else {
                SkeletonRow()
            }
        }
        .padding(.horizontal, Space.margin)
        .haptic(.done, trigger: done)
        .task {
            if request == nil { request = initial }
            await load()
        }
        .task {
            for await event in await env.realtime.events() {
                if case let .mapEvent(e) = event, e.kind == .help, e.id == requestID.description {
                    if e.op == .remove { request = nil; gone = true } else { await load() }
                }
            }
        }
    }

    @ViewBuilder private func content(_ r: HelpRequest) -> some View {
        HStack(spacing: Space.s12) {
            ReportBadge(kind: "help")
            Text(verbatim: HelpText.name(r.kind)).typeStyle(.title).foregroundStyle(Color.chalk)
            Spacer()
            if !r.isMine {
                // SAFE-1, X1: the request itself is reportable by id, so the anonymous nearby
                // form can be reported without the client ever learning who posted it.
                Menu {
                    Button { env.router.open(.reportContent(.help(r.id))) } label: { Text("Report", bundle: .module) }
                    if let requester = r.requesterID {
                        Button { env.router.open(.reportContent(.user(requester))) } label: { Text("Report person", bundle: .module) }
                    }
                } label: { Image.symbol(Symbol.more).foregroundStyle(Color.chalk).frame(width: Size.hitTarget, height: Size.hitTarget) }
                .accessibilityLabel(Text("More", bundle: .module))
            }
        }
        if r.isMine {
            Text("Your request", bundle: .module).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
        } else if let name = r.displayName {
            Text(verbatim: name).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
            if let car = r.carLabel { CarBadge(car) }
        } else {
            Text(verbatim: HelpText.anonymous).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
        }
        Text("Asked \(r.createdAt.formatted(.relative(presentation: .named))) · ends \(r.expiresAt.formatted(.relative(presentation: .named)))", bundle: .module)
            .typeStyle(.foot).foregroundStyle(Color.dust)
        if let note = r.note { Text(verbatim: note).typeStyle(.body).foregroundStyle(Color.chalk) }
        if r.isMine {
            if r.responders.isEmpty {
                Text("Nobody is on the way yet.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust)
            } else {
                Text("On the way: \(r.responders.map(\.displayName).formatted(.list(type: .and)))", bundle: .module)
                    .typeStyle(.sub).foregroundStyle(Color.go)
            }
            HStack(spacing: Space.s12) {
                PrimaryButton("I'm good", bundle: .module, isLoading: busy) { end(r) }
                SecondaryButton("Add an hour", bundle: .module, isLoading: busy) { extend(r) }
            }
        } else {
            if r.isComing {
                Text("They know you're on the way.", bundle: .module).typeStyle(.bodyStrong).foregroundStyle(Color.go)
                PrimaryButton("Directions", bundle: .module) { directions(r) }
            } else {
                if r.responderCount > 0 {
                    Text("\(r.responderCount) on the way", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust)
                }
                HStack(spacing: Space.s12) {
                    PrimaryButton("On my way", bundle: .module, isLoading: busy) { respond(r) }
                    SecondaryButton("Directions", bundle: .module) { directions(r) }
                }
            }
        }
        if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
    }

    private func load() async {
        do {
            request = try await env.gateway.helpRequest(requestID)
            error = nil
            if let r = request, !r.isMine {
                let hidden = (try? await env.safety.reportedTargets()) ?? []
                if HelpText.visible([r], hiding: hidden).isEmpty {
                    request = nil
                    gone = true
                }
            }
        } catch WaypointsError.notFound {
            request = nil
            gone = true
        } catch {
            if request == nil {
                self.error = String(localized: "Couldn't load this request. Check your connection and try again.", bundle: .module)
            }
        }
    }

    private func directions(_ r: HelpRequest) {
        env.router.open(.navigate(to: r.coordinate, name: HelpText.who(r)))
    }

    private func respond(_ r: HelpRequest) {
        busy = true
        Task {
            defer { busy = false }
            do {
                request = try await env.gateway.respondToHelp(r.id)
                done += 1
            } catch {
                self.error = String(localized: "Couldn't send that. Check your connection and try again.", bundle: .module)
            }
        }
    }

    private func end(_ r: HelpRequest) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await env.gateway.endHelp(r.id)
                done += 1
                dismiss()
            } catch {
                self.error = String(localized: "Couldn't clear it. Check your connection and try again.", bundle: .module)
            }
        }
    }

    private func extend(_ r: HelpRequest) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                request = try await env.gateway.extendHelp(r.id)
            } catch {
                self.error = String(localized: "Couldn't extend it. Check your connection and try again.", bundle: .module)
            }
        }
    }
}
