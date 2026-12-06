import Core
import DesignSystem
import SwiftUI

/// T6's list and its actions, out of the view so they can be tested.
@MainActor
@Observable
final class MembersModel {
    let teams: TeamsModel
    let teamID: TeamID
    var members: [TeamMember] = []
    var profiles: [UserID: Profile] = [:]
    var cars: [UserID: Car] = [:]
    var error: String?

    init(teams: TeamsModel, teamID: TeamID) { self.teams = teams; self.teamID = teamID }

    func load() async {
        let env = teams.env
        // SAFE-3: people the user reported stay hidden for them.
        members = ((try? await env.teams.members(of: teamID)) ?? []).filter { !teams.reported.contains(.user($0.userID)) }
        for p in (try? await env.profiles.profiles(members.map(\.userID))) ?? [] { profiles[p.userID] = p }
        for p in profiles.values where cars[p.userID] == nil {
            if let id = p.primaryCarID, let car = try? await env.garage.car(id) { cars[p.userID] = car }
        }
    }

    func kick(_ user: UserID) async {
        await act { try await self.teams.env.teams.kick(user, from: self.teamID) }
    }

    func assign(_ role: TeamRoleID, to user: UserID) async {
        await act { try await self.teams.env.teams.assign(role, to: user, in: self.teamID) }
    }

    private func act(_ body: () async throws -> Void) async {
        error = nil
        do { try await body() } catch {
            self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
        }
        await load()
    }
}

/// T6: members grouped by role in rank order. With permission, swipe for "Change role" and "Remove".
struct MembersView: View {
    let model: TeamsModel
    let teamID: TeamID
    let ownerID: UserID
    let perms: TeamPermissions
    let roles: [TeamRole]
    @State private var list: MembersModel
    @State private var changing: MemberRef?
    @State private var removing: MemberRef?

    init(model: TeamsModel, teamID: TeamID, ownerID: UserID, perms: TeamPermissions, roles: [TeamRole]) {
        self.model = model; self.teamID = teamID; self.ownerID = ownerID; self.perms = perms; self.roles = roles
        _list = State(initialValue: MembersModel(teams: model, teamID: teamID))
    }

    private var members: [TeamMember] { list.members }
    private var profiles: [UserID: Profile] { list.profiles }
    private var cars: [UserID: Car] { list.cars }

    struct MemberRef: Identifiable {
        let member: TeamMember
        var id: UserID { member.userID }
    }

    var body: some View {
        List {
            if let error = list.error {
                Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(.horizontal, Space.margin).plainRow()
            }
            ForEach(roles) { role in
                let inRole = members.filter { $0.roleID == role.id }
                if !inRole.isEmpty {
                    SectionLabel(verbatim: role.name.uppercased()).plainRow()
                    ForEach(inRole, id: \.userID) { m in row(m) }
                }
            }
            let unassigned = members.filter { m in !roles.contains { $0.id == m.roleID } }
            if !unassigned.isEmpty {
                SectionLabel("MEMBERS", bundle: .module).plainRow()
                ForEach(unassigned, id: \.userID) { m in row(m) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Members", bundle: .module))
        .sheet(item: $changing) { ref in
            RolePicker(roles: roles, member: ref.member) { role in
                changing = nil
                Task { await list.assign(role, to: ref.member.userID) }
            }
        }
        .confirmationDialog(Text("Remove \(removing.flatMap { profiles[$0.id]?.displayName } ?? String(localized: "this member", bundle: .module))?", bundle: .module),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { ref in
            Button(role: .destructive) {
                Task { await list.kick(ref.id) }
            } label: { Text("Remove", bundle: .module) }
        } message: { _ in
            Text("They'll need an invite to come back to a private team.", bundle: .module)
        }
        .task { await list.load() }
    }

    private func row(_ m: TeamMember) -> some View {
        let p = profiles[m.userID]
        let actionable = m.userID != model.me && m.userID != ownerID
        return Button { model.env.router.open(.profile(m.userID)) } label: {
            Row(Text(verbatim: p?.displayName ?? ""), subtitle: p.map { Text(verbatim: "@\($0.handle)") }, leading: {
                Avatar(name: p?.displayName ?? "", url: p?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
            }, trailing: {
                if let car = cars[m.userID] {
                    CarBadge(car.shortLabel, icon: p?.markerIcon ?? "coupe", paint: car.colorHex.flatMap { Color(paintHex: $0) } ?? .dust)
                        .lineLimit(1)
                }
            })
        }
        .buttonStyle(RowButtonStyle())
        .plainRow()
        .contextMenu {
            if m.userID != model.me {
                Button { model.env.router.open(.reportContent(.user(m.userID))) } label: { Text("Report", bundle: .module) }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if actionable && perms.contains(.kick) {
                Button(role: .destructive) { removing = MemberRef(member: m) } label: { Text("Remove", bundle: .module) }
            }
            if actionable && perms.contains(.manageRoles) {
                Button { changing = MemberRef(member: m) } label: { Text("Change role", bundle: .module) }.tint(Color.curb)
            }
        }
    }
}

/// T6 "Change role": the team's roles, the member's current one checked.
struct RolePicker: View {
    let roles: [TeamRole]
    let member: TeamMember
    let pick: (TeamRoleID) -> Void

    var body: some View {
        Sheet(Text("Change role", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(roles) { r in
                        Button { pick(r.id) } label: {
                            Row(Text(verbatim: r.name), leading: {
                                Circle().fill(r.colorHex.flatMap { Color(paintHex: $0) } ?? .dust).frame(width: Space.s12, height: Space.s12)
                            }, trailing: {
                                if member.roleID == r.id { Image.symbol(Symbol.confirm).foregroundStyle(Color.sodium).accessibilityHidden(true) }
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityAddTraits(member.roleID == r.id ? .isSelected : [])
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private extension View {
    /// A `List` row that looks like the rest of the app: no insets, no separator, `asphalt` behind.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.asphalt)
    }
}
