import Core
import DesignSystem
import SwiftUI

// MARK: K2 Listing

struct ListingScreen: View {
    let env: AppEnvironment
    let id: ListingID
    @State private var listing: Listing?
    @State private var seller: Profile?
    /// MKT-13: the seller's other live listings, capped at five.
    @State private var others: [Listing] = []
    @State private var me: UserID?
    @State private var editing = false
    @State private var failed = false
    @State private var messaging = false
    @State private var offering = false
    @State private var toast: ToastMessage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            if let l = listing {
                VStack(alignment: .leading, spacing: Space.s12) {
                    if !l.photos.isEmpty {
                        TabView {
                            ForEach(l.photos) { p in
                                MediaView(url: env.media.publicURL(bucket: .listings, path: p.path), aspectRatio: 4.0 / 3.0, cornerRadius: 0,
                                          label: Text(verbatim: l.title))
                            }
                        }
                        .tabViewStyle(.page)
                        .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    }
                    VStack(alignment: .leading, spacing: Space.s8) {
                        Text(verbatim: l.title).typeStyle(.title).foregroundStyle(Color.chalk)
                        if l.kind == .wanted { Text("Budget", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust) }
                        HStack {
                            Text(readout: Format.money(cents: l.priceCents), token: .readoutL).foregroundStyle(Color.chalk)
                                .strikethrough(l.status == .sold)
                            if l.status == .sold {
                                (l.kind == .wanted ? Text("Found", bundle: .module) : Text("Sold", bundle: .module))
                                    .typeStyle(.label).foregroundStyle(Color.brake)
                            }
                            if l.sellerID == me, l.isExpired() {
                                Text("Expired", bundle: .module).typeStyle(.label).foregroundStyle(Color.dust)
                            }
                        }
                        if l.kind == .wanted {
                            Text(verbatim: l.region).typeStyle(.sub).foregroundStyle(Color.dust)
                        } else {
                            Text(verbatim: "\(l.condition.text) · \(l.region)")
                                .typeStyle(.sub).foregroundStyle(Color.dust)
                        }
                        if let c = l.category { Text(c.title, bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust) }
                        if let f = l.fits {
                            Text("Fits: \(f.label)", bundle: .module)
                                .typeStyle(.sub).foregroundStyle(Color.chalk)
                        }
                        if !l.description.isEmpty { Text(verbatim: l.description).typeStyle(.body).foregroundStyle(Color.chalk) }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, l.photos.isEmpty ? Space.s12 : 0)
                    if let s = seller {
                        Button { env.router.open(.profile(s.userID)) } label: {
                            Row(Text(verbatim: s.displayName), subtitle: Text("Member since \(s.createdAt.formatted(.dateTime.year()))", bundle: .module), leading: {
                                Avatar(name: s.displayName, url: s.avatarPath.map { env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                            }, trailing: { Disclosure() })
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                    if !others.isEmpty {
                        SectionLabel("More from this seller", bundle: .module)
                        ForEach(others) { o in
                            Button { env.router.open(.listing(o.id)) } label: {
                                Row(Text(verbatim: o.title), subtitle: Text(readout: Format.money(cents: o.priceCents), token: .readoutM), trailing: { Disclosure() })
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                }
                .padding(.bottom, Size.row * 3)
            } else if failed {
                ErrorState(Text("Couldn't load this listing.", bundle: .module)) { Task { await load() } }.padding(.top, Size.row)
            } else {
                SkeletonBlock(height: Size.row * 5).padding(Space.margin)
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { if let l = listing { bar(l) } }
        .toast($toast)
        .toolbar {
            if let l = listing, l.sellerID != me {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { env.router.open(.reportContent(ContentRef(kind: .listing, id: l.id.description))) } label: { Text("Report", bundle: .module) }
                        Button(role: .destructive) {
                            Task {
                                do {
                                    try await env.safety.block(l.sellerID)
                                    dismiss()
                                } catch {
                                    toast = ToastMessage(Text(verbatim: message(for: error, fallback: String(localized: "Couldn't block them. Check your connection and try again.", bundle: .module))))
                                }
                            }
                        } label: { Text("Block", bundle: .module) }
                    } label: { Image.symbol(Symbol.more).foregroundStyle(Color.chalk).frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget) }
                    .accessibilityLabel(Text("More options", bundle: .module))
                }
            }
        }
        .sheet(isPresented: $editing, onDismiss: { Task { await load() } }) {
            if let l = listing { ListSomething(env: env, editing: l) }
        }
        .task { await load() }
    }

    private func bar(_ l: Listing) -> some View {
        VStack(spacing: Space.s8) {
            Text("Meet in a public place. Waypoints doesn't handle payment.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Space.s12) {
                if l.sellerID == me {
                    if l.isExpired() {
                        PrimaryButton("Relist", bundle: .module) { act { try await env.market.relist(l.id) } }
                        SecondaryButton("Edit", bundle: .module) { editing = true }
                    } else if l.status != .sold {
                        PrimaryButton(l.kind == .wanted ? "Mark as found" : "Mark as sold", bundle: .module) {
                            act { try await env.market.setStatus(.sold, for: l.id) }
                        }
                        SecondaryButton("Edit", bundle: .module) { editing = true }
                    }
                } else if l.status != .sold {
                    PrimaryButton(l.kind == .wanted ? "Message" : "Message seller", bundle: .module, isLoading: messaging) {
                        guard !messaging else { return }
                        messaging = true
                        Task {
                            do {
                                let t = try await env.messages.openThread(with: l.sellerID, listing: l.id)
                                // Only a new conversation gets the opener; an existing one opens as it is.
                                let empty = (try? await env.messages.messages(in: .thread(t.id), before: nil, limit: 1))?.isEmpty ?? true
                                env.router.open(.thread(t.id, draft: empty ? l.opener : nil))
                            } catch {
                                toast = ToastMessage(Text(verbatim: message(for: error, fallback: String(localized: "Couldn't open the conversation. Check your connection and try again.", bundle: .module))))
                            }
                            messaging = false
                        }
                    }
                    IconButton(l.savedByMe ? "bookmark.fill" : "bookmark", label: l.savedByMe ? "Unsave" : "Save", bundle: .module) {
                        act { if l.savedByMe { try await env.market.unsave(l.id) } else { try await env.market.save(l.id) } }
                    }
                }
                if let url = Route.listing(l.id).shareURL {
                    ShareLink(item: url) {
                        Image.symbol(Symbol.share)
                            .imageScale(.large)
                            .foregroundStyle(Color.chalk)
                            .frame(width: Size.hitTarget, height: Size.hitTarget)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(Text("Share", bundle: .module))
                }
            }
            if l.offersOffer(to: me) {
                SecondaryButton("Make an offer", bundle: .module, isLoading: offering) {
                    guard !offering else { return }
                    offering = true
                    Task {
                        do {
                            let t = try await env.messages.openThread(with: l.sellerID, listing: l.id)
                            env.router.open(.thread(t.id, draft: l.offer))
                        } catch {
                            toast = ToastMessage(Text(verbatim: message(for: error, fallback: String(localized: "Couldn't open the conversation. Check your connection and try again.", bundle: .module))))
                        }
                        offering = false
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.s12)
        .background(Color.tarmac)
        .overlay(alignment: .top) { Hairline() }
    }

    private func act(_ op: @escaping @Sendable @MainActor () async throws -> Void) {
        Task {
            do {
                try await op()
            } catch {
                toast = ToastMessage(Text(verbatim: message(for: error, fallback: String(localized: "Couldn't change it. Check your connection and try again.", bundle: .module))))
            }
            await load()
        }
    }

    private func load() async {
        me = await env.auth.currentSession()?.userID
        if let l = try? await env.market.listing(id) {
            // SAFE-3: a listing or seller the user reported is gone for them.
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            if hidden.hides(l) {
                listing = nil
                failed = true
                return
            }
            listing = l
            failed = false
            seller = try? await env.profiles.profile(l.sellerID)
            // MKT-13: the seller's other live listings; reported ones stay hidden (SAFE-3).
            others = Array(((try? await env.market.listings(by: l.sellerID)) ?? []).filter {
                $0.id != l.id && $0.status == .active && !$0.isExpired()
                    && !hidden.contains(ContentRef(kind: .listing, id: $0.id.description))
            }.prefix(5))
        } else {
            failed = listing == nil
        }
    }
}

