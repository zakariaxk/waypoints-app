import Foundation
import Testing
@testable import Core
@testable import MessagingFeature

@Suite struct ChatLogicTests {
    let thread = MessageTarget.thread(PreviewSeed.dmWithDevon.id)

    func message(_ id: Int64, by author: UserID = PreviewSeed.devon, at date: Date) -> Message {
        Message(id: MessageID(raw: id), target: thread, authorID: author, body: "m\(id)", createdAt: date)
    }

    @Test func groupsOneAuthorWithinFiveMinutes() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let a = message(1, at: t)
        #expect(Chat.grouped(a, message(2, at: t.addingTimeInterval(299))))
        #expect(Chat.grouped(a, message(2, at: t.addingTimeInterval(300))) == false)
        #expect(Chat.grouped(a, message(2, by: PreviewSeed.me, at: t.addingTimeInterval(10))) == false)
    }

    @Test func dayDividers() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let late = try #require(cal.date(from: DateComponents(year: 2025, month: 6, day: 1, hour: 23, minute: 59)))
        let next = late.addingTimeInterval(120)
        #expect(Chat.startsDay(nil, message(1, at: late), calendar: cal))
        #expect(Chat.startsDay(message(1, at: late), message(2, at: next), calendar: cal))
        #expect(Chat.startsDay(message(1, at: late.addingTimeInterval(-60)), message(2, at: late), calendar: cal) == false)
    }

    @Test func togglingAddsAndRemovesOnlyYours() {
        var (counts, on) = Chat.toggling(.fire, in: [])
        #expect(on && counts == [ReactionCount(reaction: .fire, count: 1, mine: true)])
        (counts, on) = Chat.toggling(.fire, in: counts)
        #expect(!on && counts.isEmpty)
        let others = [ReactionCount(reaction: .heart, count: 2, mine: false)]
        (counts, on) = Chat.toggling(.heart, in: others)
        #expect(on && counts == [ReactionCount(reaction: .heart, count: 3, mine: true)])
        (counts, on) = Chat.toggling(.heart, in: counts)
        #expect(!on && counts == others)
        (counts, _) = Chat.toggling(.wrench, in: others)
        #expect(counts.count == 2 && counts[0] == others[0])
    }

    @Test func reactionsKeepTheFixedOrder() {
        let shuffled = Reaction.allCases.reversed().map { ReactionCount(reaction: $0, count: 1, mine: false) }
        #expect(Chat.ordered(shuffled).map(\.reaction) == Reaction.allCases)
    }

    func profile(_ handle: String) -> Profile {
        var p = PreviewSeed.profiles[0]
        p.handle = handle
        return p
    }

    @Test func mentionsMatchTheLastWordCaseInsensitively() {
        let members = ["devon", "dani", "Jae", "maya", "dex", "dom", "dirk"].map(profile)
        #expect(Chat.mentions(in: "hey", among: members).isEmpty)
        #expect(Chat.mentions(in: "hey @", among: members).count == Chat.mentionLimit)
        #expect(Chat.mentions(in: "hey @ja", among: members).map(\.handle) == ["Jae"])
        #expect(Chat.mentions(in: "@JA", among: members).map(\.handle) == ["Jae"])
        #expect(Chat.mentions(in: "@de", among: members).map(\.handle) == ["devon", "dex"])
        #expect(Chat.mentions(in: "@devon ", among: members).isEmpty)   // finished word
        #expect(Chat.mentions(in: "mail@de", among: members).isEmpty)
    }

    @Test func completeReplacesOnlyTheWordBeingTyped() {
        #expect(Chat.complete("hey @de", with: "devon") == "hey @devon ")
        #expect(Chat.complete("@", with: "jae") == "@jae ")
        #expect(Chat.complete("a  @m", with: "maya") == "a  @maya ")
    }

    @Test func replyQuotesTheFirstLineAboveTheDraft() {
        #expect(Chat.reply(quoting: "Lot is open\nsecond line", draft: "") == "> Lot is open\n")
        #expect(Chat.reply(quoting: "Lot is open", draft: "on my way") == "> Lot is open\non my way")
        #expect(Chat.reply(quoting: "", draft: "") == "> \n")
    }

    @Test func listingPinStatus() {
        func l(_ kind: ListingKind = .part, _ status: ListingStatus = .active, updated: Date? = .now) -> Listing {
            Listing(sellerID: PreviewSeed.devon, kind: kind, title: "Wheels", priceCents: 100, condition: .used,
                    region: "Cherry Hill", status: status, updatedAt: updated)
        }
        #expect(Chat.status(of: l()) == "Active")
        #expect(Chat.status(of: l(.part, .sold)) == "Sold")
        #expect(Chat.status(of: l(.wanted, .sold)) == "Found")
        #expect(Chat.status(of: l(.part, .removed)) == "Removed")
        #expect(Chat.status(of: l(.part, .pending)) == "Pending")
        #expect(Chat.status(of: l(updated: .now.addingTimeInterval(-Listing.expiresAfter - 1))) == "Expired")
    }
}

@MainActor
@Suite struct ChatModelTests {
    let env = PreviewEnvironment.make()
    var target: MessageTarget { .thread(PreviewSeed.dmWithDevon.id) }

    @Test func loadsTheThreadOldestFirst() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        #expect(!model.loadFailed)
        #expect(model.threadOther == PreviewSeed.devon)
        #expect(model.title == PreviewSeed.profiles.first { $0.userID == PreviewSeed.devon }?.displayName)
        let ids = model.items.map(\.message.id)
        #expect(ids == ids.sorted())
        #expect(model.items.allSatisfy { $0.state == .sent })
        #expect(model.reachedStart == (model.items.count < Chat.pageSize))
        for item in model.items { #expect(model.profiles[item.message.authorID] != nil) }
    }

    @Test func sendConfirmsInPlace() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        let before = model.items.count
        #expect(await model.send("See you at the lot"))
        #expect(model.items.count == before + 1)
        let last = try #require(model.items.last)
        #expect(last.state == .sent && last.message.body == "See you at the lot" && last.message.id.raw > 0)
        #expect(last.id == "m\(last.message.id.raw)")
    }

    @Test func aFailedSendStaysAsFailedAndRetries() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        for i in 0..<5 { #expect(await model.send("burst \(i)")) }
        #expect(await model.send("too fast"))          // composer clears; the row shows the failure
        let failed = try #require(model.items.last)
        #expect(failed.state == .failed)
        #expect(model.error == "You're doing that a lot. Try again in a few minutes.")
        try await Task.sleep(for: .seconds(5.1))
        await model.retry(failed)
        #expect(model.items.last?.state == .sent)
        #expect(model.items.filter { $0.message.body == "too fast" }.count == 1)
    }

    @Test func signedOutCannotSend() async {
        let model = ChatModel(env: PreviewEnvironment.make(signedIn: false), target: target)
        #expect(await model.send("hi") == false)
        #expect(model.items.isEmpty)
    }

    @Test func deleteMarksYourMessageDeletedAndDropsFailedOnes() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        #expect(await model.send("typo"))
        let mine = try #require(model.items.last)
        model.delete(mine)
        #expect(await eventually { model.items.first { $0.id == mine.id }?.message.deletedAt != nil })
        let local = ChatItem(id: "local", message: Message(id: MessageID(raw: -1), target: target, authorID: PreviewSeed.me, body: "x"), state: .failed)
        model.items.append(local)
        model.delete(local)
        #expect(!model.items.contains { $0.id == "local" })
        let sending = ChatItem(id: "sending", message: local.message, state: .sending)
        model.items.append(sending)
        model.delete(sending)
        #expect(model.items.contains { $0.id == "sending" })
    }

    @Test func reportedMessagesAndAuthorsStayHidden() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        let theirs = try #require(model.items.first { $0.message.authorID == PreviewSeed.devon })
        try await env.safety.report(ContentRef(kind: .message, id: String(theirs.message.id.raw)), reason: .spam, note: nil)
        let again = ChatModel(env: env, target: target)
        await again.load()
        #expect(!again.items.contains { $0.message.id == theirs.message.id })
        try await env.safety.report(.user(PreviewSeed.devon), reason: .harassment, note: nil)
        let third = ChatModel(env: env, target: target)
        await third.load()
        #expect(!third.items.contains { $0.message.authorID == PreviewSeed.devon })
    }

    @Test func reactionToggleIsOptimisticAndLands() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        let m = try #require(model.items.first).message.id
        let had = model.reactions[m]?.first { $0.reaction == .wrench }?.mine ?? false
        model.toggle(.wrench, on: m)
        #expect((model.reactions[m]?.first { $0.reaction == .wrench }?.mine ?? false) != had)
        #expect(await eventually {
            ((try? await env.messages.reactions(for: [m]))?[m]?.first { $0.reaction == .wrench }?.mine ?? false) != had
        })
    }

    @Test func muteAndUnmuteTheThread() async throws {
        let model = ChatModel(env: env, target: target)
        await model.load()
        let mute = MuteTarget.thread(PreviewSeed.dmWithDevon.id)
        #expect(await model.setMute(mute, .eightHours))
        #expect(model.isMuted(mute))
        #expect(await model.setMute(mute, nil))
        #expect(!model.isMuted(mute))
    }
}

@MainActor
func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
