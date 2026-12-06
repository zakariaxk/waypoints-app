import Core
import DesignSystem
import PhotosUI
import SwiftUI

// MARK: G10 Edit profile

struct EditProfile: View {
    let ctx: GarageContext
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original: Profile?
    @State private var name = ""
    @State private var handle = ""
    @State private var bio = ""
    @State private var region = ""
    @State private var photo: PhotosPickerItem?
    @State private var picked: UIImage?
    @State private var pick = false
    @State private var error: String?
    @State private var saving = false

    private var changed: Bool {
        guard let o = original else { return false }
        return photo != nil || o.displayName != name || o.handle != handle || o.bio != bio || (o.homeRegion ?? "") != region
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    Button { pick = true } label: {
                        // SOC-6: the picked photo previews in the circle it will be cropped to.
                        Group {
                            if let picked {
                                Image(uiImage: picked).resizable().scaledToFill()
                                    .frame(width: Avatar.Diameter.s96.rawValue, height: Avatar.Diameter.s96.rawValue)
                                    .clipShape(Circle())
                            } else {
                                Avatar(name: name, url: ctx.url(.avatars, original?.avatarPath), size: .s96)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) { Image.symbol(Symbol.camera).foregroundStyle(Color.sodium) }
                    }
                    .buttonStyle(PressScaleStyle())
                    .photosPicker(isPresented: $pick, selection: $photo, matching: .images)
                    .onChange(of: photo) {
                        if let photo {
                            Task {
                                picked = (try? await photo.loadTransferable(type: Data.self)).flatMap { UIImage(data: $0) }
                            }
                        }
                    }
                    Field("Name", text: $name, bundle: .module, limit: 30)
                    Field("Handle", text: $handle, bundle: .module, limit: 20).textInputAutocapitalization(.never)
                    Field("Bio", text: $bio, bundle: .module, limit: 160, axis: .vertical)
                    Field("Home region", text: $region, prompt: "Like 'South Jersey'", bundle: .module, limit: 40)
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                }
                .padding(Space.margin)
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(Text("Edit profile", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { QuietButton("Cancel", bundle: .module) { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { QuietButton("Save", bundle: .module) { save() }.disabled(!changed || saving) }
            }
        }
        .task {
            guard let p = try? await ctx.env.profiles.myProfile() else { return }
            original = p; name = p.displayName; handle = p.handle; bio = p.bio; region = p.homeRegion ?? ""
        }
    }

    private func save() {
        saving = true
        let item = photo
        let update = ProfileUpdate(handle: handle == original?.handle ? nil : handle.lowercased(), displayName: name, bio: bio,
                                   homeRegion: region.isEmpty ? nil : region)
        Task {
            error = await EditProfile.save(update, env: ctx.env) { try await item?.loadTransferable(type: Data.self) }
            if error == nil {
                onSave()
                dismiss()
            }
            saving = false
        }
    }

    /// G10: uploads the new avatar if there is one, then saves; nil on success, else the line to show.
    static func save(_ update: ProfileUpdate, env: AppEnvironment, photo: () async throws -> Data?) async -> String? {
        do {
            var update = update
            if let data = try await photo() {
                update.avatarPath = try await env.media.upload(data, contentType: "image/jpeg", to: .avatars, progress: { _ in }).path
            }
            try await env.profiles.updateMyProfile(update)
            return nil
        } catch WaypointsError.conflict {
            return String(localized: "That handle is taken.", bundle: .module)
        } catch WaypointsError.rateLimited {
            return GarageCopy.rateLimited
        } catch {
            return String(localized: "Couldn't save. Check your connection and try again.", bundle: .module)
        }
    }
}

// MARK: G11 Friends

/// G11's lists and actions, out of the view so they can be tested.
@MainActor
@Observable
final class FriendsModel {
    let env: AppEnvironment
    var friends: [Friend] = []
    var requests: [FriendRequest] = []
    var found: [Profile] = []
    var handle = ""
    var meID: UserID?
    var requested: Set<UserID> = []
    var sending: Set<UserID> = []
    var toast: ToastMessage?

    init(env: AppEnvironment) { self.env = env }

    func load() async {
        friends = (try? await env.friends.friends()) ?? []
        requests = (try? await env.friends.incomingRequests()) ?? []
        requested.formUnion(((try? await env.friends.outgoingRequests()) ?? []).map(\.profile.userID))
        if let me = try? await env.profiles.myProfile() { handle = me.handle; meID = me.userID }
    }

    func search(_ query: String) async {
        guard !query.isEmpty else { found = []; return }
        found = (try? await env.profiles.search(query, limit: 20)) ?? []
    }

    func add(_ id: UserID) async {
        guard !sending.contains(id) else { return }
        sending.insert(id)
        defer { sending.remove(id) }
        askForNotifications()
        do {
            try await env.friends.sendRequest(to: id)
            requested.insert(id)
        } catch WaypointsError.rateLimited {
            toast = ToastMessage(Text(GarageCopy.rateLimited))
        } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
    }

    func accept(_ id: UserID) async {
        do { try await env.friends.acceptRequest(from: id) } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
        await load()
    }

    /// Unfriends, declines, or cancels.
    func remove(_ id: UserID) async {
        do { try await env.friends.remove(id) } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
        await load()
    }
}

struct FriendsScreen: View {
    let ctx: GarageContext
    @State private var model: FriendsModel
    @State private var tab = 0
    @State private var query = ""
    @State private var scanning = false
    @Environment(\.dismiss) private var dismiss

    init(ctx: GarageContext) {
        self.ctx = ctx
        _model = State(initialValue: FriendsModel(env: ctx.env))
    }

    private var friends: [Friend] { model.friends }
    private var requests: [FriendRequest] { model.requests }
    private var found: [Profile] { model.found }
    private var handle: String { model.handle }
    private var meID: UserID? { model.meID }
    private var requested: Set<UserID> { model.requested }
    private var sending: Set<UserID> { model.sending }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Field("Find people", text: $query, prompt: "Search by handle", bundle: .module).padding(Space.margin)
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        ForEach(found.filter { $0.userID != meID }) { p in
                            let friend = friends.contains { $0.profile.userID == p.userID }
                            Row(Text(verbatim: p.displayName), subtitle: Text(verbatim: "@\(p.handle)"), leading: {
                                Avatar(name: p.displayName, size: .s40)
                            }, trailing: {
                                SecondaryButton(friend ? "Friends" : requested.contains(p.userID) ? "Requested" : "Add", bundle: .module) {
                                    Task { await model.add(p.userID) }
                                }
                                    .frame(width: Size.row * 2.2)
                                    .disabled(friend || requested.contains(p.userID) || sending.contains(p.userID))
                            })
                        }
                    } else {
                        if let meID, let url = Route.profile(meID).shareURL {
                            ShareLink(item: url) { Row(Text("Invite a friend", bundle: .module), trailing: { Image.symbol(Symbol.share) }) }
                        }
                        if let meID, let link = ProfileLink.url(for: meID) {
                            NavigationLink {
                                QRCodeScreen(Text("My code", bundle: .module), heading: Text(verbatim: "@\(handle)"),
                                             caption: Text("Have them scan it in Friends to add you.", bundle: .module), url: link)
                            } label: { Row(Text("My code", bundle: .module), trailing: { Disclosure() }) }
                            .buttonStyle(RowButtonStyle())
                        }
                        if CodeScanner.isAvailable {
                            Button { scanning = true } label: {
                                Row(Text("Scan", bundle: .module), subtitle: Text("Add someone from their code", bundle: .module), trailing: { Image.symbol(Symbol.camera) })
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                        SegmentedSwitch(selection: $tab, options: [(0, "Friends"), (1, "Requests")], bundle: .module)
                            .padding(.horizontal, Space.margin)
                        if tab == 0 {
                            ForEach(friends) { f in
                                Row(Text(verbatim: f.profile.displayName), subtitle: f.primaryCar.map { Text(verbatim: $0.shortLabel) },
                                    leading: { Avatar(name: f.profile.displayName, size: .s40) })
                                    .swipeActions { Button(String(localized: "Remove", bundle: .module), role: .destructive) { Task { await model.remove(f.profile.userID) } } }
                                    .contextMenu { Button(String(localized: "Remove", bundle: .module), role: .destructive) { Task { await model.remove(f.profile.userID) } } }
                            }
                        } else {
                            if requests.isEmpty {
                                Text("No requests.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                            }
                            ForEach(requests) { r in
                                Row(Text(verbatim: r.profile.displayName), subtitle: Text(verbatim: "@\(r.profile.handle)"), leading: {
                                    Avatar(name: r.profile.displayName, size: .s40)
                                }, trailing: {
                                    HStack {
                                        SecondaryButton("Accept", bundle: .module) { Task { await model.accept(r.profile.userID) } }
                                        .frame(width: Size.row * 1.8)
                                        QuietButton("Decline", bundle: .module) { Task { await model.remove(r.profile.userID) } }
                                    }
                                })
                            }
                        }
                    }
                }
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(Text("Friends", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toast($model.toast)
        }
        .fullScreenCover(isPresented: $scanning) {
            ScanSheet { id in
                scanning = false
                dismiss()
                ctx.env.router.open(.profile(id))
            }
        }
        .task { await model.load() }
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await model.search(query)
        }
    }
}
