import Core
import DesignSystem
import SwiftUI

// MARK: K4 Yours

struct Yours: View {
    let env: AppEnvironment
    @State private var tab = 0
    @State private var selling: [Listing] = []
    @State private var saved: [Listing] = []
    @State private var error: String?
    @State private var listing = false
    @State private var loaded = false

    var body: some View {
        // A plain List only for its swipe actions (K4); rows keep the Row look on asphalt.
        List {
            Group {
                SegmentedSwitch(selection: $tab, options: [(0, "Selling"), (1, "Saved")], bundle: .module).padding(Space.margin)
                if let error {
                    Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(.horizontal, Space.margin)
                }
                let list = tab == 0 ? selling : saved
                if !loaded {
                    SkeletonRow()
                } else if list.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s8) {
                        (tab == 0 ? Text("You haven't listed anything.", bundle: .module) : Text("Nothing saved yet.", bundle: .module))
                            .typeStyle(.body).foregroundStyle(Color.dust)
                        if tab == 0 { QuietButton("List something", bundle: .module) { listing = true } }
                    }
                    .padding(Space.margin)
                }
                ForEach(list) { l in
                    Button { env.router.open(.listing(l.id)) } label: {
                        Row(Text(verbatim: l.title), subtitle: (l.kind == .wanted ? Text("Budget ", bundle: .module) : Text(verbatim: ""))
                            + Text(readout: Format.money(cents: l.priceCents), token: .readoutM), leading: {
                            MediaView(url: l.photos.first.map { env.media.publicURL(bucket: .listings, path: $0.path) }, aspectRatio: 1,
                                      cornerRadius: Radius.r6, label: Text(verbatim: l.title))
                                .frame(width: Size.hitTarget, height: Size.hitTarget)
                                .allowsHitTesting(false)
                        }, trailing: {
                            Text(verbatim: l.statusText).typeStyle(.foot)
                        })
                    }
                    .buttonStyle(RowButtonStyle())
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if tab == 0, l.status != .removed {
                            Button(role: .destructive) { act { try await env.market.setStatus(.removed, for: l.id) } } label: { Text("Remove", bundle: .module) }
                                .tint(Color.brake)
                            if l.isExpired() {
                                Button { act { try await env.market.relist(l.id) } } label: { Text("Relist", bundle: .module) }.tint(Color.sodium)
                            } else if l.status != .sold {
                                Button { act { try await env.market.setStatus(.sold, for: l.id) } } label: { l.kind == .wanted ? Text("Found", bundle: .module) : Text("Sold", bundle: .module) }
                                    .tint(Color.sodium)
                            }
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.asphalt)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Yours", bundle: .module))
        .sheet(isPresented: $listing, onDismiss: { Task { await load() } }) { ListSomething(env: env) }
        .task { await load() }
        .refreshable { await load() }
    }

    private func act(_ op: @escaping @Sendable @MainActor () async throws -> Void) {
        Task {
            do {
                try await op()
                error = nil
            } catch {
                self.error = message(for: error, fallback: String(localized: "Couldn't change it. Check your connection and try again.", bundle: .module))
            }
            await load()
        }
    }

    private func load() async {
        do {
            if let me = await env.auth.currentSession()?.userID { selling = try await env.market.listings(by: me) }
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            saved = try await env.market.savedListings()
                .filter { !hidden.hides($0) }
        } catch {
            if self.error == nil {
                self.error = String(localized: "Couldn't load your listings. Check your connection and try again.", bundle: .module)
            }
        }
        loaded = true
    }
}
