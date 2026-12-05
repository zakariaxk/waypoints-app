import Core
import Foundation

/// A message on screen: confirmed, sending, or failed.
struct ChatItem: Identifiable, Hashable {
    enum State: Hashable { case sent, sending, failed }
    var id: String
    var message: Message
    var state: State
}

@MainActor
@Observable
final class ChatModel {
    let env: AppEnvironment
    let target: MessageTarget
    var items: [ChatItem] = []
    var profiles: [UserID: Profile] = [:]
    var roles: [UserID: TeamRole] = [:]
    var title = ""
    var me: UserID?
    var loadingOlder = false
    var reachedStart = false
    var canDelete = false
    var listing: Listing?
    var members: [Profile] = []
    var teamID: TeamID?
    var offline = false
    var error: String?
    var loadFailed = false
    var restore: String?
    /// MSG-11: reaction counts per message, loaded one page at a time.
    var reactions: [MessageID: [ReactionCount]] = [:]
    /// SAFE-12: the caller's active mutes.
    var mutes: Set<MuteTarget> = []
    /// SAFE-3: messages and authors the user has reported stay hidden for them.
    var reported: Set<ContentRef> = []
    /// The other party of a DM thread, for muting the person.
    var threadOther: UserID?

    init(env: AppEnvironment, target: MessageTarget) { self.env = env; self.target = target }

    func load() async {
        me = await env.auth.currentSession()?.userID
        reported = (try? await env.safety.reportedTargets()) ?? []
        switch target {
        case let .channel(id):
            if let c = try? await env.teams.channel(id) {
                title = "#\(c.name)"
                teamID = c.teamID
                canDelete = (try? await env.teams.myPermissions(in: c.teamID).contains(.deleteMessages)) ?? false
                let teamRoles = (try? await env.teams.roles(of: c.teamID)) ?? []
                let ms = (try? await env.teams.members(of: c.teamID)) ?? []
                for m in ms { if let r = teamRoles.first(where: { $0.id == m.roleID }) { roles[m.userID] = r } }
                members = (try? await env.profiles.profiles(ms.map(\.userID))) ?? []
                for p in members { profiles[p.userID] = p }
            }
        case let .thread(id):
            if let t = try? await env.messages.threads().first(where: { $0.id == id }), let me {
                let other = t.other(than: me)
                threadOther = other
                if let p = try? await env.profiles.profile(other) { profiles[other] = p; title = p.displayName }
                if let l = t.listingID, let found = try? await env.market.listing(l),
                   !reported.contains(ContentRef(kind: .listing, id: found.id.description)) { listing = found }
            }
        }
        guard let page = try? await env.messages.messages(in: target, before: nil, limit: Chat.pageSize) else { loadFailed = true; return }
        loadFailed = false
        reachedStart = page.count < Chat.pageSize
        items = page.reversed().filter { !hidden($0) }.map { ChatItem(id: "m\($0.id.raw)", message: $0, state: .sent) }
            + items.filter { i in i.state != .sent || !page.contains { $0.id == i.message.id } }
        await resolveAuthors()
        await loadReactions(page)
        await refreshMutes()
        markRead()
    }

    /// MSG-11: one bounded query per page of messages.
    private func loadReactions(_ page: [Message]) async {
        guard let found = try? await env.messages.reactions(for: page.map(\.id)) else { return }
        reactions.merge(found) { _, new in new }
    }

    /// MSG-11: optimistic toggle; rolls back by refetching on failure.
    func toggle(_ reaction: Reaction, on id: MessageID) {
        let (counts, on) = Chat.toggling(reaction, in: reactions[id] ?? [])
        reactions[id] = counts
        Task {
            do {
                try await env.messages.setReaction(reaction, on: id, to: on)
            } catch {
                self.error = String(localized: "Couldn't update the reaction. Check your connection and try again.", bundle: .module)
                if let found = try? await env.messages.reactions(for: [id]) {
                    reactions[id] = found[id]
                }
            }
        }
    }

    // SAFE-12

    func isMuted(_ target: MuteTarget) -> Bool { mutes.contains(target) }

    func refreshMutes() async {
        if let found = try? await env.messages.mutes() { mutes = found }
    }

    /// Returns false and shows the error line on failure.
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

    /// SAFE-3: a message or its author is in the reported set.
    private func hidden(_ m: Message) -> Bool {
        reported.contains(ContentRef(kind: .message, id: String(m.id.raw)))
            || reported.contains(ContentRef(kind: .user, id: m.authorID.description))
    }

    func listen() async {
        for await m in await env.messages.live(target) {
            if hidden(m) { continue }
            if let i = items.firstIndex(where: { $0.message.id == m.id }) {
                items[i].message = m
            } else if let i = items.firstIndex(where: { $0.state == .sending && $0.message.body == m.body && $0.message.authorID == m.authorID }) {
                items[i] = ChatItem(id: "m\(m.id.raw)", message: m, state: .sent)
            } else {
                items.append(ChatItem(id: "m\(m.id.raw)", message: m, state: .sent))
            }
            await resolveAuthors()
            markRead()
        }
    }

    /// MSG-10: offline disables the composer; loaded messages stay on screen.
    func watchConnection() async {
        for await state in await env.realtime.connectionState() {
            switch state {
            case .offline: offline = true
            case .live:
                offline = false
                if loadFailed { await load() }
            case .connecting, .reconnecting: break
            }
        }
    }

    func loadOlder() async {
        guard !loadingOlder, !reachedStart, let first = items.first(where: { $0.state == .sent })?.message.id else { return }
        loadingOlder = true
        guard let page = try? await env.messages.messages(in: target, before: first, limit: Chat.pageSize) else { loadingOlder = false; return }
        reachedStart = page.count < Chat.pageSize
        items.insert(contentsOf: page.reversed().filter { !hidden($0) }.map { ChatItem(id: "m\($0.id.raw)", message: $0, state: .sent) }, at: 0)
        loadingOlder = false
        if !page.isEmpty { restore = "m\(first.raw)" }
        await resolveAuthors()
        await loadReactions(page)
    }

    private func resolveAuthors() async {
        let missing = Set(items.map(\.message.authorID)).filter { profiles[$0] == nil }
        guard !missing.isEmpty else { return }
        for p in (try? await env.profiles.profiles(Array(missing))) ?? [] { profiles[p.userID] = p }
    }

    private func markRead() {
        guard let last = items.last(where: { $0.state == .sent })?.message.id else { return }
        let t = target
        Task { try? await env.messages.markRead(t, upTo: last) }
    }

    func send(_ text: String, attachment: String? = nil) async -> Bool {
        guard let me else { return false }
        if case .blocked = await env.safety.check(text) {
            error = String(localized: "That message can't be sent.", bundle: .module)
            return false
        }
        error = nil
        let local = ChatItem(id: UUID().uuidString, message: Message(id: MessageID(raw: -Int64(items.count) - 1), target: target,
                                                                     authorID: me, body: text, attachmentPath: attachment),
                             state: .sending)
        items.append(local)
        do {
            let m = try await env.messages.send(text, attachmentPath: attachment, to: target)
            if let i = items.firstIndex(where: { $0.id == local.id }) {
                if items.contains(where: { $0.message.id == m.id }) { items.remove(at: i) } else {
                    items[i] = ChatItem(id: "m\(m.id.raw)", message: m, state: .sent)
                }
            }
        } catch {
            if case WaypointsError.rateLimited = error { self.error = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module) }
            if let i = items.firstIndex(where: { $0.id == local.id }) { items[i].state = .failed }
        }
        return true
    }

    func retry(_ item: ChatItem) async {
        items.removeAll { $0.id == item.id }
        _ = await send(item.message.body, attachment: item.message.attachmentPath)
    }

    func delete(_ item: ChatItem) {
        // A `.sending` item's network call is in flight: deleting the row locally leaves the
        // send to land invisible. `.failed` items have nothing in flight and can go.
        guard item.state != .sending else { return }
        guard item.state == .sent else { items.removeAll { $0.id == item.id }; return }
        Task {
            do {
                try await env.messages.delete(item.message.id)
                if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].message.deletedAt = .now }
            } catch {
                self.error = String(localized: "Couldn't delete the message. Check your connection and try again.", bundle: .module)
            }
        }
    }
}

