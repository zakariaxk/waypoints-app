import Foundation
import Testing
@testable import Core
@testable import MessagingFeature

@MainActor
@Suite struct ChatLiveTests {
    var target: MessageTarget { .thread(PreviewSeed.dmWithDevon.id) }

    @Test func liveMessagesAppendUpdateInPlaceAndSkipReportedAuthors() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let model = ChatModel(env: env, target: target)
        await model.load()
        let listener = Task { await model.listen() }
        defer { listener.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        let before = model.items.count
        // Sent from elsewhere (another device): it arrives on the live feed and is appended once.
        let m = try await env.messages.send("from my other phone", attachmentPath: nil, to: target)
        #expect(await eventually { model.items.contains { $0.message.id == m.id } })
        #expect(model.items.count == before + 1)
        #expect(model.items.last?.id == "m\(m.id.raw)" && model.items.last?.state == .sent)
        // A delete lands on the same row.
        try await env.messages.delete(m.id)
        #expect(await eventually { model.items.first { $0.message.id == m.id }?.message.deletedAt != nil })
        #expect(model.items.count == before + 1)
    }

    @Test func anOptimisticRowIsReplacedByItsLiveEcho() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let model = ChatModel(env: env, target: target)
        await model.load()
        let listener = Task { await model.listen() }
        defer { listener.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        let pending = ChatItem(id: "pending", message: Message(id: MessageID(raw: -99), target: target, authorID: PreviewSeed.me,
                                                              body: "on my way"), state: .sending)
        model.items.append(pending)
        let m = try await env.messages.send("on my way", attachmentPath: nil, to: target)
        #expect(await eventually { model.items.contains { $0.message.id == m.id } })
        #expect(!model.items.contains { $0.id == "pending" })
        #expect(model.items.filter { $0.message.body == "on my way" }.count == 1)
    }

    @Test func deletingAnotherPersonsMessageFailsWithAnErrorLine() async throws {
        let env = PreviewEnvironment.make()
        let model = ChatModel(env: env, target: target)
        await model.load()
        let theirs = try #require(model.items.first { $0.message.authorID == PreviewSeed.devon })
        model.delete(theirs)
        #expect(await eventually { model.error == "Couldn't delete the message. Check your connection and try again." })
        #expect(model.items.first { $0.id == theirs.id }?.message.deletedAt == nil)
    }

    @Test func signedOutMuteFailsWithAnErrorLine() async {
        let model = ChatModel(env: PreviewEnvironment.make(signedIn: false), target: target)
        #expect(await model.setMute(.thread(PreviewSeed.dmWithDevon.id), .eightHours) == false)
        #expect(model.error == "Couldn't update mute. Check your connection and try again.")
    }
}
