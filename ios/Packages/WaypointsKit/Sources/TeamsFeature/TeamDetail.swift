import Core
import DesignSystem
import PhotosUI
import SwiftUI

/// T5 Team and the screens it opens: edit team, role editor, meets, garage.

/// T5's data and actions, out of the view so they can be tested.
@MainActor
@Observable
final class TeamDetailModel {
    let teams: TeamsModel
    let teamID: TeamID
    var team: Team?
    var perms: TeamPermissions = []
    var roles: [TeamRole] = []
    var error: String?
    var failed = false
    var standings: [TeamStanding]?
    var standingsFailed = false

    init(teams: TeamsModel, teamID: TeamID) { self.teams = teams; self.teamID = teamID }

    func reload() async {
        let env = teams.env
        failed = false
        guard let found = try? await env.teams.team(teamID) else { failed = team == nil; return }
        team = found
        if teams.selected != teamID {
            teams.selected = teamID
            await teams.loadTeam()
        }
        perms = (try? await env.teams.myPermissions(in: teamID)) ?? []
        roles = (try? await env.teams.roles(of: teamID)) ?? []
        let ranks = try? await env.teams.standings(including: teamID)
        if let ranks { standings = ranks }
        standingsFailed = ranks == nil
    }

    /// TEAM-11: the team's rank this week; nothing while loading.
    var standingNote: Text? {
        if standingsFailed { return Text("Couldn't load the standings.", bundle: .module) }
        guard let standings else { return nil }
        guard let s = standings.first(where: { $0.id == teamID }) else { return Text("No votes yet this week.", bundle: .module) }
        return Text("Rank \(s.rank)", bundle: .module)
    }

    /// Deletes (owner) or leaves the team, then closes the screen with `dismiss`.
    func deleteTeam(dismiss: () -> Void) async {
        await act { try await self.teams.env.teams.deleteTeam(self.teamID); self.teams.selected = nil; await self.teams.load(); dismiss() }
    }

    func leave(dismiss: () -> Void) async {
        await act { try await self.teams.env.teams.leave(self.teamID); self.teams.selected = nil; await self.teams.load(); dismiss() }
    }

    func addChannel(_ typed: String) async {
        let name = TeamsRules.channelName(typed)
        guard !name.isEmpty else { return }
        await act { try await self.teams.env.teams.saveChannel(Channel(teamID: self.teamID, name: name, kind: .text, sort: self.teams.channels.count)) }
    }

    func rename(_ c: Channel, to typed: String) async {
        var c = c
        c.name = TeamsRules.channelName(typed)
        guard !c.name.isEmpty else { return }
        let renamed = c
        await act { try await self.teams.env.teams.saveChannel(renamed) }
    }

    func move(_ c: Channel, by offset: Int) async {
        let changed = TeamsRules.moved(c, by: offset, in: teams.channels)
        await act { for ch in changed { try await self.teams.env.teams.saveChannel(ch) } }
    }

    func deleteChannel(_ id: ChannelID) async {
        await act { try await self.teams.env.teams.deleteChannel(id) }
    }

    private func act(_ body: () async throws -> Void) async {
        error = nil
        do { try await body() } catch {
            self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
        }
        await teams.loadTeam()
    }
}

struct TeamDetail: View {
    let model: TeamsModel
    let teamID: TeamID
    @State private var detail: TeamDetailModel
    @State private var typed = ""
    @State private var newChannel = ""
    @State private var renaming: Channel?
    @State private var renameText = ""
    @State private var editingRole: TeamRole?
    @State private var editingTeam = false
    @State private var mutePrompt: MutePrompt?
    @Environment(\.dismiss) private var dismiss

    init(model: TeamsModel, teamID: TeamID) {
        self.model = model
        self.teamID = teamID
        _detail = State(initialValue: TeamDetailModel(teams: model, teamID: teamID))
    }

    private var team: Team? { detail.team }
    private var perms: TeamPermissions { detail.perms }
    private var roles: [TeamRole] { detail.roles }
    private var standings: [TeamStanding]? { detail.standings }
    private var standingNote: Text? { detail.standingNote }

    var body: some View {
        ScrollView {
            if let t = team {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: Space.s8) {
                        TeamIcon(team: t, env: model.env, size: Avatar.Diameter.s96.rawValue)
                        Text(verbatim: t.name).typeStyle(.title).foregroundStyle(Color.chalk)
                        Text(verbatim: t.tag).typeStyle(.readoutS).foregroundStyle(Color.sodium)
                        if !t.about.isEmpty { Text(verbatim: t.about).typeStyle(.body).foregroundStyle(Color.chalk) }
                        Text("\(t.memberCount) members", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    }
                    .padding(Space.margin)
                    NavigationLink { StandingsView(model: model) } label: {
                        Row(Text("Showdown votes this week", bundle: .module), subtitle: standingNote, trailing: {
                            if let s = standings?.first(where: { $0.id == teamID }) {
                                Text(verbatim: "\(s.score)").typeStyle(.readoutS).foregroundStyle(Color.chalk)
                            }
                            Disclosure()
                        })
                    }
                    .buttonStyle(RowButtonStyle())
                    if let code = t.inviteCode, let url = Route.joinTeam(code: code).shareURL {
                        NavigationLink {
                            QRCodeScreen(Text("Invite people", bundle: .module), heading: Text(verbatim: t.name),
                                         caption: Text("Scan to join, or share the link.", bundle: .module), url: url)
                        } label: { Row(Text("Invite people", bundle: .module), trailing: { Disclosure() }) }
                        .buttonStyle(RowButtonStyle())
                    }
                    NavigationLink { MembersView(model: model, teamID: teamID, ownerID: t.ownerID, perms: perms, roles: roles) } label: {
                        Row(Text("Members", bundle: .module), trailing: { Disclosure() })
                    }
                    .buttonStyle(RowButtonStyle())
                    NavigationLink { TeamMeets(model: model, teamID: teamID) } label: {
                        Row(Text("Meets", bundle: .module), trailing: { Disclosure() })
                    }
                    .buttonStyle(RowButtonStyle())
                    TeamGarage(model: model, teamID: teamID)
                    if perms.contains(.manageTeam) {
                        Button { editingTeam = true } label: { Row(Text("Edit team", bundle: .module), trailing: { Disclosure() }) }
                            .buttonStyle(RowButtonStyle())
                    }
                    // SAFE-12: muting the team silences its channels' pushes and badge.
                    Button { mutePrompt = MutePrompt(target: .team(teamID), name: t.name) } label: {
                        Row(Text("Mute team", bundle: .module), trailing: {
                            if model.isMuted(.team(teamID)) { MutedGlyph() } else { Disclosure() }
                        })
                    }
                    .buttonStyle(RowButtonStyle())
                    // SAFE-1: a team can be reported; its owner is not the viewer's own team.
                    if t.ownerID != model.me {
                        Button { model.env.router.open(.reportContent(ContentRef(kind: .team, id: teamID.description))) } label: {
                            Row(Text("Report team", bundle: .module), trailing: { Disclosure() })
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                    if perms.contains(.manageChannels) { channelsSection }
                    if perms.contains(.manageRoles) { rolesSection }
                    VStack(spacing: Space.s12) {
                        if let error = detail.error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                        if t.ownerID == model.me {
                            Field("Type the team name to delete it", text: $typed, bundle: .module)
                            DestructiveButton("Delete team", confirmTitle: "Delete team", consequence: "Channels, roles, and messages are deleted.", bundle: .module) {
                                Task { await detail.deleteTeam { dismiss() } }
                            }
                            .disabled(typed != t.name)
                        } else {
                            DestructiveButton("Leave team", confirmTitle: "Leave team", consequence: "You'll need an invite to come back to a private team.", bundle: .module) {
                                Task { await detail.leave { dismiss() } }
                            }
                        }
                    }
                    .padding(Space.margin)
                }
            } else if detail.failed {
                ErrorState(Text("Couldn't load this team. Check your connection and try again.", bundle: .module)) { Task { await detail.reload() } }
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .alert(Text("Rename channel", bundle: .module), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(text: $renameText) { Text("Name", bundle: .module) }.textInputAutocapitalization(.never)
            Button { if let c = renaming { renaming = nil; Task { await detail.rename(c, to: renameText) } } } label: { Text("Rename", bundle: .module) }
            Button(role: .cancel) { renaming = nil } label: { Text("Cancel", bundle: .module) }
        }
        .sheet(item: $editingRole, onDismiss: { Task { await detail.reload() } }) { r in
            RoleEditor(model: model, role: r, isTop: r.id == roles.first?.id)
        }
        .sheet(isPresented: $editingTeam) {
            if let t = team {
                EditTeam(model: model, team: t) { saved in
                    detail.team = saved
                    Task { await model.load() }
                }
            }
        }
        .task { await detail.reload() }
        .muteDialog($mutePrompt, model: model)
    }

    private var channelsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("CHANNELS", bundle: .module)
            ForEach(model.channels) { c in
                let muted = model.isMuted(.channel(c.id))
                Menu {
                    Button { mutePrompt = MutePrompt(target: .channel(c.id), name: c.name) }
                    label: {
                        if muted { Text("Unmute", bundle: .module) } else { Text("Mute", bundle: .module) }
                    }
                    Button { renameText = c.name; renaming = c } label: { Text("Rename", bundle: .module) }
                    if c.id != model.channels.first?.id { Button { Task { await detail.move(c, by: -1) } } label: { Text("Move up", bundle: .module) } }
                    if c.id != model.channels.last?.id { Button { Task { await detail.move(c, by: 1) } } label: { Text("Move down", bundle: .module) } }
                    Button(role: .destructive) { Task { await detail.deleteChannel(c.id) } } label: { Text("Delete", bundle: .module) }
                } label: {
                    Row(Text(verbatim: c.kind == .text ? "# \(c.name)" : c.name), trailing: {
                        HStack(spacing: Space.s8) {
                            if muted { MutedGlyph() }
                            Image.symbol(Symbol.more).accessibilityHidden(true)
                        }
                    })
                }
                .buttonStyle(RowButtonStyle())
            }
            HStack(alignment: .bottom, spacing: Space.s12) {
                Field("New channel", text: $newChannel, prompt: "lowercase-with-hyphens", bundle: .module, limit: 30)
                    .textInputAutocapitalization(.never)
                SecondaryButton("Add", bundle: .module) {
                    let typed = newChannel
                    newChannel = ""
                    Task { await detail.addChannel(typed) }
                }
                .frame(width: Size.wideButton)
            }
            .padding(.horizontal, Space.margin)
        }
    }

    private var rolesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("ROLES", bundle: .module)
            ForEach(roles) { r in
                Button { editingRole = r } label: {
                    Row(Text(verbatim: r.name), subtitle: Text(verbatim: TeamsRules.summary(r.permissions)), leading: {
                        Circle().fill(r.colorHex.flatMap { Color(paintHex: $0) } ?? .dust).frame(width: Space.s12, height: Space.s12)
                    }, trailing: { Disclosure() })
                }
                .buttonStyle(RowButtonStyle())
            }
            Button {
                editingRole = TeamRole(teamID: teamID, name: "", rank: TeamsRules.newRoleRank(roles), permissions: [])
            } label: {
                Row(Text("Add role", bundle: .module), leading: { Image.symbol(Symbol.add).foregroundStyle(Color.sodium) })
            }
            .buttonStyle(RowButtonStyle())
        }
    }
}

/// T5 "Edit team": icon, name, about, and whether anyone can find it. Needs manage team.
struct EditTeam: View {
    let model: TeamsModel
    let team: Team
    let onSave: (Team) -> Void
    @State private var name: String
    @State private var about: String
    @State private var isPublic: Bool
    @State private var iconPath: String?
    @State private var photo: PhotosPickerItem?
    @State private var working = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: TeamsModel, team: Team, onSave: @escaping (Team) -> Void) {
        self.model = model
        self.team = team
        self.onSave = onSave
        _name = State(initialValue: team.name)
        _about = State(initialValue: team.about)
        _isPublic = State(initialValue: team.isPublic)
        _iconPath = State(initialValue: team.iconPath)
    }

    private var draft: Team {
        var t = team
        t.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        t.about = about.trimmingCharacters(in: .whitespacesAndNewlines)
        t.isPublic = isPublic
        t.iconPath = iconPath
        return t
    }

    var body: some View {
        Sheet(Text("Edit team", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    IconPicker(model: model, team: draft, photo: $photo, iconPath: $iconPath)
                    Field("Name", text: $name, bundle: .module, limit: 40)
                    Field("About", text: $about, bundle: .module, limit: 300, axis: .vertical)
                    Row(Text("Anyone can find and join", bundle: .module), showsDivider: false, trailing: { Toggle(isOn: $isPublic) { Text("Anyone can find and join", bundle: .module) }.labelsHidden().tint(.sodium) })
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Save", bundle: .module, isLoading: working) {
                        working = true
                        error = nil
                        let t = draft
                        Task {
                            switch await model.save(team: t) {
                            case let .success(saved):
                                onSave(saved)
                                dismiss()
                            case let .failure(f):
                                error = f.message
                            }
                            working = false
                        }
                    }
                    .disabled(draft.name.isEmpty)
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
    }
}

/// T5 role editor: name, a color from 8 swatches, and the six permissions.
struct RoleEditor: View {
    let model: TeamsModel
    let isTop: Bool
    @State private var role: TeamRole
    @State private var isNew: Bool
    @State private var working = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: TeamsModel, role: TeamRole, isTop: Bool) {
        self.model = model
        self.isTop = isTop
        _role = State(initialValue: role)
        _isNew = State(initialValue: role.name.isEmpty)
    }

    private var swatches: [ColorToken] {
        [Palette.chalk, Palette.dust, Palette.gravel, Palette.seam, Palette.sodium, Palette.brake, Palette.go, Palette.xenon]
    }

    private var permissionRows: [(TeamPermissions, LocalizedStringKey, LocalizedStringKey)] {
        [(.manageTeam, "Manage team", "Edit the team's icon, name, and about."),
         (.manageChannels, "Manage channels", "Add, rename, reorder, and delete channels."),
         (.manageRoles, "Manage roles", "Edit roles and change members' roles."),
         (.kick, "Remove members", "Remove members from the team."),
         (.deleteMessages, "Delete messages", "Delete anyone's messages in the team."),
         (.hostMeets, "Host meets", "Start meets for the team.")]
    }

    var body: some View {
        Sheet(isNew ? Text("New role", bundle: .module) : Text("Edit role", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    Field("Name", text: $role.name, bundle: .module, limit: 30)
                    SectionLabel("COLOR", bundle: .module)
                    HStack(spacing: Space.s12) {
                        ForEach(swatches) { s in
                            Button { role.colorHex = s.hex } label: {
                                Circle().fill(s.color).frame(width: Space.s32, height: Space.s32)
                                    .overlay(Circle().strokeBorder(role.colorHex == s.hex ? Color.sodium : .clear, lineWidth: Size.Marker.ring))
                                    .frame(width: Size.hitTarget, height: Size.hitTarget)
                            }
                            .buttonStyle(PressScaleStyle())
                            .accessibilityLabel(Text(verbatim: s.name))
                            .accessibilityAddTraits(role.colorHex == s.hex ? .isSelected : [])
                        }
                    }
                    SectionLabel("PERMISSIONS", bundle: .module)
                    VStack(spacing: 0) {
                        ForEach(Array(permissionRows.enumerated()), id: \.offset) { _, p in
                            Row(Text(p.1, bundle: .module), subtitle: Text(p.2, bundle: .module), trailing: {
                                Toggle(isOn: Binding(get: { role.permissions.contains(p.0) },
                                                     set: { on in if on { role.permissions.insert(p.0) } else { role.permissions.remove(p.0) } })) {
                                    Text(p.1, bundle: .module)
                                }
                                .labelsHidden().tint(.sodium)
                            })
                        }
                    }
                    .disabled(isTop)
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Save role", bundle: .module, isLoading: working) {
                        let r = role
                        run { await model.save(role: r) }
                    }
                    .disabled(role.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !isNew && !isTop {
                        DestructiveButton("Delete role", confirmTitle: "Delete role", consequence: "Members with this role keep their place in the team without it.", bundle: .module) {
                            let id = role.id
                            run { await model.deleteRole(id) }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
    }

    private func run(_ body: @escaping () async -> TeamSaveFailure?) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            if let failure = await body() { error = failure.message } else { dismiss() }
            working = false
        }
    }
}

/// Why "Edit team" or the role editor didn't save: the line the sheet shows.
struct TeamSaveFailure: Error, Equatable {
    let message: String

    static let rateLimited = TeamSaveFailure(message: String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module))
    static let failed = TeamSaveFailure(message: String(localized: "Couldn't save. Check your connection and try again.", bundle: .module))

    static func from(_ error: any Error) -> TeamSaveFailure {
        if case WaypointsError.rateLimited = error { return .rateLimited }
        return .failed
    }
}

extension TeamsModel {
    /// T5 "Edit team" save, after the SAFE-4 word check posts, listings, and messages use.
    func save(team t: Team) async -> Result<Team, TeamSaveFailure> {
        if case .blocked = await env.safety.check(t.name + " " + t.about) {
            return .failure(TeamSaveFailure(message: String(localized: "That team can't be saved.", bundle: .module)))
        }
        do { return .success(try await env.teams.updateTeam(t)) } catch { return .failure(.from(error)) }
    }

    /// The role editor's save: nil on success.
    func save(role: TeamRole) async -> TeamSaveFailure? {
        if case .blocked = await env.safety.check(role.name) {
            return TeamSaveFailure(message: String(localized: "That role can't be saved.", bundle: .module))
        }
        var r = role
        r.name = r.name.trimmingCharacters(in: .whitespacesAndNewlines)
        do { _ = try await env.teams.saveRole(r); return nil } catch { return .from(error) }
    }

    func deleteRole(_ id: TeamRoleID) async -> TeamSaveFailure? {
        do { try await env.teams.deleteRole(id); return nil } catch { return .from(error) }
    }
}

/// T5 "Meets": the team's meets that have not ended.
struct TeamMeets: View {
    let model: TeamsModel
    let teamID: TeamID
    @State private var meets: [Meet]?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let meets {
                    if meets.isEmpty {
                        Text("No meets planned for this team.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                    }
                    ForEach(meets) { m in
                        Button { model.env.router.open(.meet(m.id)) } label: {
                            Row(Text(verbatim: m.title), subtitle: m.placeName.isEmpty ? nil : Text(verbatim: m.placeName), trailing: {
                                Text(readout: m.startsAt.formatted(date: .abbreviated, time: .shortened), token: .readoutS)
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                } else {
                    SkeletonRow(); SkeletonRow(); SkeletonRow()
                }
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Meets", bundle: .module))
        .task {
            var list = (try? await model.env.teams.meets(of: teamID)) ?? []
            if list.isEmpty, let me = model.me {
                list = ((try? await model.env.meets.upcomingMeets(for: me)) ?? []).filter { $0.teamID == teamID }
            }
            meets = list.filter {
                !model.reported.contains(ContentRef(kind: .meet, id: $0.id.description))
                    && !model.reported.contains(ContentRef(kind: .user, id: $0.hostID.description))
            }
        }
    }
}

/// TEAM-12: the members' public cars as a chip row; each chip opens the car.
struct TeamGarage: View {
    let model: TeamsModel
    let teamID: TeamID
    @State private var cars: [Car]?
    @State private var owners: [UserID: Profile] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let cars, !cars.isEmpty {
                SectionLabel("GARAGE", bundle: .module)
                ScrollView(.horizontal) {
                    HStack(spacing: Space.s8) {
                        ForEach(cars) { chip($0) }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.s8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .task { await load() }
    }

    private func chip(_ car: Car) -> some View {
        let owner = owners[car.ownerID]
        return Button { model.env.router.open(.car(car.id)) } label: {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(verbatim: owner?.displayName ?? "").typeStyle(.foot).foregroundStyle(Color.chalk).lineLimit(1)
                CarBadge(car.shortLabel, icon: owner?.markerIcon ?? "coupe",
                         paint: car.colorHex.flatMap { Color(paintHex: $0) } ?? .dust)
            }
            .padding(.horizontal, Space.s12)
            .padding(.vertical, Space.s8)
            .background(Color.concrete, in: RoundedRectangle(cornerRadius: Radius.r12))
        }
        .buttonStyle(PressScaleStyle())
    }

    private func load() async {
        let members = ((try? await model.env.teams.members(of: teamID)) ?? [])
            .filter { !model.reported.contains(ContentRef(kind: .user, id: $0.userID.description)) }
        for p in (try? await model.env.profiles.profiles(members.map(\.userID))) ?? [] { owners[p.userID] = p }
        var found: [Car] = []
        for m in members { found.append(contentsOf: (try? await model.env.garage.cars(of: m.userID)) ?? []) }
        cars = found
    }
}
