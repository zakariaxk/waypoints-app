import Core
import DesignSystem
import SwiftUI

/// The Teams tab (plan 10.7 T1, T4, T5, T6) and routes `team`, `joinTeam`.
public enum TeamsFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        let model = TeamsModel(env: env, registry: registry)
        registry.registerTab(.teams, badge: { model.badgeUnread }) { AnyView(TeamsHome(model: model)) }
        registry.registerRoute(.team, presentation: .push(tab: .teams)) { route in
            guard case let .team(id) = route else { return nil }
            return AnyView(TeamDetail(model: model, teamID: id))
        }
        registry.registerRoute(.joinTeam, presentation: .sheet) { route in
            guard case let .joinTeam(code) = route else { return nil }
            return AnyView(FindOrStart(model: model, code: code))
        }
        registry.registerDebugScreen("standings") { AnyView(NavigationStack { StandingsView(model: model) }) }
        model.start()
    }
}

@MainActor
@Observable
final class TeamsModel {
    let env: AppEnvironment
    let registry: FeatureRegistry
    var teams: [Team] = []
    var selected: TeamID?
    var channels: [Channel] = []
    var threads: [MessageThread] = []
    /// DM counterparts and voice occupants, for names and avatars.
    var people: [UserID: Profile] = [:]
    var friends: Set<UserID> = []
    var upcoming: Meet?
    var channelUnread: [ChannelID: Int] = [:]
    /// TEAM-4: who is in each voice channel of the selected team.
    var occupants: [ChannelID: [VoiceOccupant]] = [:]
    var unread = 0
    /// SAFE-12: active mutes and per-channel unread for every team (badge exclusion).
    var mutes: Set<MuteTarget> = []
    var allChannelUnread: [ChannelID: Int] = [:]
    private var channelTeam: [ChannelID: TeamID] = [:]
    var me: UserID?
    /// SAFE-3: teams and people the user has reported stay hidden for them.
    var reported: Set<ContentRef> = []
    var loaded = false
    var failed = false
    var error: String?

    init(env: AppEnvironment, registry: FeatureRegistry) { self.env = env; self.registry = registry }

    func start() {
        let env = self.env
        Task { [weak self] in
            for await n in await env.messages.unreadCount() { self?.unread = n }
        }
    }

    func load() async {
        me = await env.auth.currentSession()?.userID
        reported = (try? await env.safety.reportedTargets()) ?? []
        let mine = try? await env.teams.myTeams()
        failed = mine == nil && teams.isEmpty
        if let mine { teams = mine.filter { !reported.contains(ContentRef(kind: .team, id: $0.id.description)) } }
        if let found = try? await env.messages.threads(), let me {
            threads = found.filter { !reported.contains(.user($0.other(than: me))) }
        }
        await refreshMutes()
        friends = Set(((try? await env.friends.friends()) ?? []).map(\.id))
        if let me { await loadPeople(threads.map { $0.other(than: me) }) }
        if selected.map({ id in !teams.contains { $0.id == id } }) ?? true { selected = teams.first?.id }
        await loadTeam()
        loaded = true
    }

    /// SAFE-12: the badge counts nothing from muted threads, people, channels, or teams.
    var badgeUnread: Int {
        guard let me else { return unread }
        return TeamsRules.badge(total: unread, threads: threads, me: me, channelUnread: allChannelUnread,
                                channelTeam: channelTeam, mutes: mutes)
    }

    func isMuted(_ target: MuteTarget) -> Bool { mutes.contains(target) }

    /// Loads mutes and the unread of every text channel I belong to (one RPC).
    func refreshMutes() async {
        mutes = (try? await env.messages.mutes()) ?? mutes
        var owner: [ChannelID: TeamID] = [:]
        for t in teams {
            for c in ((try? await env.teams.channels(of: t.id)) ?? []) where c.kind == .text { owner[c.id] = t.id }
        }
        channelTeam = owner
        allChannelUnread = (try? await env.messages.unreadCounts(in: Array(owner.keys))) ?? [:]
    }

    /// Returns false and shows the error line on failure.
    @discardableResult
    func setMute(_ target: MuteTarget, _ duration: MuteDuration?) async -> Bool {
        do {
            try await env.messages.setMute(target, for: duration)
            await refreshMutes()
            return true
        } catch {
            self.error = String(localized: "Couldn't update mute. Check your connection and try again.", bundle: .module)
            return false
        }
    }

    /// A message request: accepting befriends them, refusing blocks them; then the lists reload.
    func answer(_ other: UserID, accept: Bool) async {
        error = nil
        do {
            if accept { try await env.friends.sendRequest(to: other) } else { try await env.safety.block(other) }
        } catch {
            self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
        }
        await load()
    }

    func loadTeam() async {
        guard let id = selected else { channels = []; upcoming = nil; channelUnread = [:]; occupants = [:]; return }
        channels = (try? await env.teams.channels(of: id)) ?? []
        channelUnread = (try? await env.messages.unreadCounts(in: channels.filter { $0.kind == .text }.map(\.id))) ?? [:]
        var meets = (try? await env.teams.meets(of: id)) ?? []
        if meets.isEmpty, let me { meets = ((try? await env.meets.upcomingMeets(for: me)) ?? []).filter { $0.teamID == id } }
        upcoming = meets.first { !reported.contains(ContentRef(kind: .meet, id: $0.id.description)) && !reported.contains(.user($0.hostID)) }
        await loadOccupants()
    }

    /// TEAM-4: refreshed on appear and every 20 s while T1 is visible.
    func loadOccupants() async {
        let voice = channels.filter { $0.kind == .voice }.map(\.id)
        guard !voice.isEmpty else { occupants = [:]; return }
        guard let found = try? await env.gateway.voiceOccupants(voice) else { return }
        occupants = found
        await loadPeople(found.values.flatMap { $0 }.compactMap { UserID(string: $0.userID) })
    }

    private func loadPeople(_ ids: [UserID]) async {
        let missing = Array(Set(ids.filter { people[$0] == nil }))
        guard !missing.isEmpty else { return }
        for p in (try? await env.profiles.profiles(missing)) ?? [] { people[p.userID] = p }
    }
}

/// The rules T1, T4, and T5 apply, kept out of the views so they can be tested.
enum TeamsRules {
    /// SAFE-12: the unread total minus what muted threads, people, channels, and teams hold.
    static func badge(total: Int, threads: [MessageThread], me: UserID, channelUnread: [ChannelID: Int],
                      channelTeam: [ChannelID: TeamID], mutes: Set<MuteTarget>) -> Int {
        var muted = 0
        for t in threads where mutes.contains(.thread(t.id)) || mutes.contains(.user(t.other(than: me))) {
            muted += t.unreadCount
        }
        for (c, n) in channelUnread where mutes.contains(.channel(c)) || channelTeam[c].map({ mutes.contains(.team($0)) }) == true {
            muted += n
        }
        return max(0, total - muted)
    }

    /// T7: a DM whose last message came from someone who is not a friend waits under "Requests".
    static func isRequest(_ t: MessageThread, me: UserID, friends: Set<UserID>) -> Bool {
        guard t.kind == .dm, let last = t.lastMessage else { return false }
        return last.authorID != me && !friends.contains(t.other(than: me))
    }

    /// Unread counts arrive capped at 99, so 99 means "99 or more".
    static func unreadLabel(_ n: Int) -> String { n >= 99 ? "99+" : "\(n)" }

    /// T4: a single word of six or more characters may be an invite code.
    static func looksLikeInvite(_ s: String) -> Bool { s.count >= 6 && !s.contains(where: \.isWhitespace) }

    /// T4 "Tag": 2–5 letters, uppercase.
    static func tag(_ s: String) -> String { String(s.uppercased().filter(\.isLetter).prefix(5)) }

    /// T5 channel names: "Night Run " → "night-run", at most 30 characters.
    static func channelName(_ s: String) -> String {
        String(s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).joined(separator: "-").prefix(30))
    }

    /// The channels whose `sort` must change after moving `channel` by `offset`; empty when it cannot move.
    static func moved(_ channel: Channel, by offset: Int, in channels: [Channel]) -> [Channel] {
        var list = channels
        guard let i = list.firstIndex(of: channel), list.indices.contains(i + offset) else { return [] }
        list.swapAt(i, i + offset)
        return list.enumerated().compactMap { n, c in
            guard c.sort != n else { return nil }
            var updated = c
            updated.sort = n
            return updated
        }
    }

    /// T5 role rows: what a role may do, in permission order.
    static func summary(_ p: TeamPermissions) -> String {
        let names: [(TeamPermissions, String)] = [
            (.manageTeam, String(localized: "team", bundle: .module)),
            (.manageChannels, String(localized: "channels", bundle: .module)),
            (.manageRoles, String(localized: "roles", bundle: .module)),
            (.kick, String(localized: "remove members", bundle: .module)),
            (.deleteMessages, String(localized: "delete messages", bundle: .module)),
            (.hostMeets, String(localized: "host meets", bundle: .module)),
        ]
        let list = names.filter { p.contains($0.0) }.map(\.1)
        return list.isEmpty ? String(localized: "No permissions", bundle: .module) : list.formatted(.list(type: .and))
    }

    /// A new role ranks just above the highest role below the owner (Owner 100, Member 0, highest
    /// first): new roles sit between Member and Owner and never tie with or outrank the owner.
    static func newRoleRank(_ roles: [TeamRole]) -> Int {
        min(99, (roles.map(\.rank).filter { $0 < 100 }.max() ?? 0) + 10)
    }
}

// MARK: Mutes

/// SAFE-12: which mute a dialog is editing.
struct MutePrompt {
    let target: MuteTarget
    let name: String
}

extension View {
    /// The mute dialog shared by T1 rows and T5: durations, or Unmute when active.
    func muteDialog(_ prompt: Binding<MutePrompt?>, model: TeamsModel) -> some View {
        confirmationDialog(Text("Mute", bundle: .module),
                           isPresented: Binding(get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: prompt.wrappedValue) { p in
            if model.isMuted(p.target) {
                Button { Task { await model.setMute(p.target, nil) } } label: { Text("Unmute", bundle: .module) }
            } else {
                ForEach(MuteDuration.allCases, id: \.self) { d in
                    Button { Task { await model.setMute(p.target, d) } } label: { Text(muteDurationTitle(d), bundle: .module) }
                }
            }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: { p in
            Text(verbatim: p.name)
        }
    }
}

func muteDurationTitle(_ d: MuteDuration) -> LocalizedStringKey {
    switch d {
    case .eightHours: "8 hours"
    case .week: "1 week"
    case .untilTurnedOn: "Until turned back on"
    }
}

/// The bell-slash that replaces an unread count on anything muted.
struct MutedGlyph: View {
    var body: some View {
        Image.symbol("bell.slash").imageScale(.small).foregroundStyle(Color.dust)
            .accessibilityLabel(Text("Muted", bundle: .module))
    }
}
