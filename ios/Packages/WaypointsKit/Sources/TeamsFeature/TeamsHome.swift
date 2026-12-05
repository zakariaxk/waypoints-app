import Core
import DesignSystem
import SwiftUI

/// T1 Teams: the rail of teams and DMs, and the selected team's channels.
struct TeamsHome: View {
    @Bindable var model: TeamsModel
    @State private var dms = false
    @State private var showFind: FindOrStart.Mode?
    @State private var showStandings = false
    @State private var mutePrompt: MutePrompt?

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(Color.seam).frame(width: Size.Marker.innerStroke)
            ScrollView {
                if !model.loaded {
                    SkeletonRow(); SkeletonRow(); SkeletonRow()
                } else if dms || model.teams.isEmpty && !model.threads.isEmpty {
                    directMessages
                } else if let team = model.teams.first(where: { $0.id == model.selected }) {
                    teamPane(team)
                } else if model.failed {
                    ErrorState(Text("Couldn't load your teams. Check your connection and try again.", bundle: .module)) { Task { await model.load() } }
                } else {
                    VStack(alignment: .leading, spacing: Space.s16) {
                        Text("Teams are where your people talk. Join one or start your own.", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
                        PrimaryButton("Find a team", bundle: .module) { showFind = .find }
                        SecondaryButton("Start a team", bundle: .module) { showFind = .start }
                    }
                    .padding(Space.margin)
                }
            }
            .refreshable { await model.load() }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text("Teams", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { IconButton("list.number", label: "Standings", bundle: .module) { showStandings = true } }
        }
        .navigationDestination(isPresented: $showStandings) { StandingsView(model: model) }
        .sheet(item: $showFind, onDismiss: { Task { await model.load() } }) { FindOrStart(model: model, code: "", mode: $0) }
        .muteDialog($mutePrompt, model: model)
        .task { await model.load() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { break }
                await model.loadOccupants()
            }
        }
    }

    private var rail: some View {
        ScrollView {
            VStack(spacing: Space.s12) {
                Button { dms = true } label: {
                    Image.symbol("bubble.left.and.bubble.right").imageScale(.large)
                        .foregroundStyle(dms ? Color.sodium : Color.chalk)
                        .frame(width: Size.hitTarget, height: Size.hitTarget)
                        .background(Color.concrete, in: RoundedRectangle(cornerRadius: Radius.r12))
                        .overlay(alignment: .topTrailing) {
                            if model.badgeUnread > 0 {
                                Text(verbatim: "\(model.badgeUnread)").typeStyle(.readoutS).foregroundStyle(Color.sodium)
                                    .padding(.horizontal, Space.s4).background(Color.sodiumDim, in: RoundedRectangle(cornerRadius: Radius.r6))
                            }
                        }
                }
                .accessibilityLabel(Text("Direct messages", bundle: .module))
                .accessibilityValue(model.badgeUnread > 0 ? Text("\(model.badgeUnread) unread", bundle: .module) : Text(verbatim: ""))
                .accessibilityAddTraits(dms ? .isSelected : [])
                .buttonStyle(PressScaleStyle())
                Hairline().frame(width: Size.hitTarget)
                ForEach(model.teams) { t in
                    Button {
                        dms = false
                        model.selected = t.id
                        Task { await model.loadTeam() }
                    } label: { TeamIcon(team: t, env: model.env, size: Size.hitTarget, selected: !dms && model.selected == t.id) }
                    .buttonStyle(PressScaleStyle())
                }
                IconButton(Symbol.add, label: "Find or start a team", bundle: .module) { showFind = .find }
            }
            .padding(.vertical, Space.s12)
        }
        .scrollIndicators(.hidden)
        .frame(width: Size.hitTarget + Space.s20)
        .background(Color.tarmac)
    }

    private func teamPane(_ team: Team) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.env.router.open(.team(team.id)) } label: {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(verbatim: team.name).typeStyle(.title).foregroundStyle(Color.chalk).multilineTextAlignment(.leading)
                    HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                        Text(verbatim: team.tag).typeStyle(.readoutS).foregroundStyle(Color.sodium)
                        Text("\(team.memberCount) members", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], Space.margin)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            SectionLabel("TEXT", bundle: .module)
            ForEach(model.channels.filter { $0.kind == .text }) { c in
                let muted = model.isMuted(.channel(c.id))
                Button { model.env.router.open(.channel(c.id)) } label: {
                    Row(Text(verbatim: "# \(c.name)").fontWeight(!muted && (model.channelUnread[c.id] ?? 0) > 0 ? nil : .regular), trailing: {
                        HStack(spacing: Space.s8) {
                            if muted {
                                MutedGlyph()
                            } else if let n = model.channelUnread[c.id], n > 0 {
                                Text(verbatim: TeamsRules.unreadLabel(n)).typeStyle(.readoutS).foregroundStyle(Color.chalk)
                                    .accessibilityLabel(Text("\(n) unread", bundle: .module))
                            }
                        }
                    })
                }
                .buttonStyle(RowButtonStyle())
                .contextMenu {
                    Button { mutePrompt = MutePrompt(target: .channel(c.id), name: "#\(c.name)") }
                    label: {
                        if muted { Text("Unmute", bundle: .module) } else { Text("Mute", bundle: .module) }
                    }
                }
            }
            let voice = model.channels.filter { $0.kind == .voice }
            if !voice.isEmpty && model.registry.canOpen(.voice(voice[0].id)) {
                SectionLabel("VOICE", bundle: .module)
                ForEach(voice) { c in
                    Button { model.env.router.open(.voice(c.id)) } label: {
                        Row(Text(verbatim: c.name), leading: { Image.symbol(Symbol.speaker).foregroundStyle(Color.dust) },
                            trailing: { occupantStack(model.occupants[c.id] ?? []) })
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
            if let m = model.upcoming {
                SectionLabel("UPCOMING", bundle: .module)
                Button { model.env.router.open(.meet(m.id)) } label: {
                    Row(Text(verbatim: m.title), subtitle: m.placeName.isEmpty ? nil : Text(verbatim: m.placeName), trailing: {
                        Text(readout: m.startsAt.formatted(date: .abbreviated, time: .shortened), token: .readoutS)
                    })
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    /// TEAM-4: up to 4 avatars of who is in the channel, then "+N".
    @ViewBuilder
    private func occupantStack(_ list: [VoiceOccupant]) -> some View {
        if !list.isEmpty {
            HStack(spacing: -Space.s8) {
                ForEach(list.prefix(4)) { o in
                    let p = UserID(string: o.userID).flatMap { model.people[$0] }
                    Avatar(name: p?.displayName ?? o.name,
                           url: p?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s28)
                }
                if list.count > 4 {
                    Text(verbatim: "+\(list.count - 4)").typeStyle(.readoutS).foregroundStyle(Color.dust)
                        .padding(.leading, Space.s12)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(list.count) in voice", bundle: .module))
        }
    }

    private var directMessages: some View {
        let requests = model.threads.filter { t in model.me.map { TeamsRules.isRequest(t, me: $0, friends: model.friends) } ?? false }
        let rest = model.threads.filter { t in !requests.contains(t) }
        return VStack(alignment: .leading, spacing: 0) {
            if model.threads.isEmpty {
                Text("No messages yet.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
            }
            if let error = model.error {
                Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(.horizontal, Space.margin)
            }
            if !requests.isEmpty {
                SectionLabel("REQUESTS", bundle: .module)
                ForEach(requests) { threadRow($0, request: true) }
                SectionLabel("MESSAGES", bundle: .module)
            }
            ForEach(rest) { threadRow($0, request: false) }
        }
    }

    private func threadRow(_ t: MessageThread, request: Bool) -> some View {
        let other = model.me.map { t.other(than: $0) }
        let p = other.flatMap { model.people[$0] }
        // SAFE-12: muted thread or muted person: no unread badge, small muted glyph.
        let muted = model.isMuted(.thread(t.id)) || (other.map { model.isMuted(.user($0)) } ?? false)
        return Button { model.env.router.open(.thread(t.id)) } label: {
            Row(p.map { Text(verbatim: $0.displayName) } ?? Text("Driver", bundle: .module),
                subtitle: t.lastMessage.map { Text(verbatim: $0.body) } ?? (t.kind == .listing ? Text("About a listing", bundle: .module) : nil),
                leading: {
                    Avatar(name: p?.displayName ?? "", url: p?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                        .overlay(alignment: .bottomTrailing) {
                            if t.kind == .listing {
                                Image.symbol(Symbol.market).symbolVariant(.fill).imageScale(.small).foregroundStyle(Color.sodium)
                                    .accessibilityLabel(Text("Listing", bundle: .module))
                            }
                        }
                }, trailing: {
                    if request, let other {
                        HStack {
                            QuietButton("Accept", bundle: .module) { answer { try await model.env.friends.sendRequest(to: other) } }
                            QuietButton("Block", bundle: .module) { answer { try await model.env.safety.block(other) } }
                        }
                    } else if let d = t.lastMessage?.createdAt {
                        VStack(alignment: .trailing, spacing: Space.s2) {
                            Text(verbatim: d.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))).typeStyle(.foot)
                            if muted {
                                MutedGlyph()
                            } else if t.unreadCount > 0 {
                                Text(verbatim: TeamsRules.unreadLabel(t.unreadCount)).typeStyle(.readoutS).foregroundStyle(Color.sodium)
                            }
                        }
                    }
                })
                .lineLimit(2)
        }
        .buttonStyle(RowButtonStyle())
        .contextMenu {
            if let other {
                Button { mutePrompt = MutePrompt(target: .user(other), name: p?.displayName ?? "") }
                label: {
                    if model.isMuted(.user(other)) { Text("Unmute", bundle: .module) }
                    else { Text("Mute", bundle: .module) + Text(verbatim: " \(p?.displayName ?? "")") }
                }
            }
            Button { mutePrompt = MutePrompt(target: .thread(t.id), name: p?.displayName ?? "") }
            label: {
                if model.isMuted(.thread(t.id)) { Text("Unmute", bundle: .module) }
                else { Text("Mute conversation", bundle: .module) }
            }
        }
    }

    private func answer(_ body: @escaping () async throws -> Void) {
        model.error = nil
        Task {
            do { try await body() } catch {
                model.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
            }
            await model.load()
        }
    }
}

struct TeamIcon: View {
    let team: Team
    let env: AppEnvironment
    let size: CGFloat
    var selected = false
    var body: some View {
        Group {
            if let path = team.iconPath {
                MediaView(url: env.media.publicURL(bucket: .teams, path: path), aspectRatio: 1, cornerRadius: Radius.r12, label: Text(verbatim: team.name))
            } else {
                Text(verbatim: String(team.tag.prefix(2))).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
                    .frame(width: size, height: size)
                    .background(Color.curb, in: RoundedRectangle(cornerRadius: Radius.r12))
            }
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: Radius.r12).strokeBorder(selected ? Color.sodium : .clear, lineWidth: Size.Marker.ring))
        .accessibilityLabel(Text(verbatim: team.name))
    }
}
