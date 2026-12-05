import Core
import DesignSystem
import SwiftUI

/// T6: members grouped by role in rank order. With permission, swipe for "Change role" and "Remove".
struct MembersView: View {
    let model: TeamsModel
    let teamID: TeamID
    let ownerID: UserID
    let perms: TeamPermissions
    let roles: [TeamRole]
    @State private var members: [TeamMember] = []
    @State private var profiles: [UserID: Profile] = [:]
    @State private var cars: [UserID: Car] = [:]
    @State private var changing: MemberRef?
    @State private var removing: MemberRef?
    @State private var error: String?

    struct MemberRef: Identifiable {
        let member: TeamMember
        var id: UserID { member.userID }
    }

    var body: some View {
        List {
            if let error {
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
        .sheet(item: $changing) { ref in rolePicker(ref.member) }
        .confirmationDialog(Text("Remove \(removing.flatMap { profiles[$0.id]?.displayName } ?? String(localized: "this member", bundle: .module))?", bundle: .module),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { ref in
            Button(role: .destructive) {
                act { try await model.env.teams.kick(ref.id, from: teamID) }
            } label: { Text("Remove", bundle: .module) }
        } message: { _ in
            Text("They'll need an invite to come back to a private team.", bundle: .module)
        }
        .task { await load() }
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

    private func rolePicker(_ m: TeamMember) -> some View {
        Sheet(Text("Change role", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(roles) { r in
                        Button {
                            changing = nil
                            act { try await model.env.teams.assign(r.id, to: m.userID, in: teamID) }
                        } label: {
                            Row(Text(verbatim: r.name), leading: {
                                Circle().fill(r.colorHex.flatMap { Color(paintHex: $0) } ?? .dust).frame(width: Space.s12, height: Space.s12)
                            }, trailing: {
                                if m.roleID == r.id { Image.symbol(Symbol.confirm).foregroundStyle(Color.sodium).accessibilityHidden(true) }
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityAddTraits(m.roleID == r.id ? .isSelected : [])
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func act(_ body: @escaping () async throws -> Void) {
        error = nil
        Task {
            do { try await body() } catch {
                self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
            }
            await load()
        }
    }

    private func load() async {
        // SAFE-3: people the user reported stay hidden for them.
        members = ((try? await model.env.teams.members(of: teamID)) ?? []).filter { !model.reported.contains(.user($0.userID)) }
        for p in (try? await model.env.profiles.profiles(members.map(\.userID))) ?? [] { profiles[p.userID] = p }
        for p in profiles.values where cars[p.userID] == nil {
            if let id = p.primaryCarID, let car = try? await model.env.garage.car(id) { cars[p.userID] = car }
        }
    }
}

private extension View {
    /// A `List` row that looks like the rest of the app: no insets, no separator, `asphalt` behind.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.asphalt)
    }
}
