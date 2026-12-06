import SwiftUI
import Testing
@testable import Core
@testable import MessagingFeature

/// Media that refuses everything, so the attachment error paths run.
private struct FailingMedia: MediaStore {
    func upload(_ data: Data, contentType: String, to bucket: MediaBucket,
                progress: @escaping @Sendable (Double) -> Void) async throws -> StoredMedia { throw WaypointsError.offline }
    func delete(_ media: StoredMedia) async throws { throw WaypointsError.offline }
    func publicURL(bucket: MediaBucket, path: String) -> URL { URL(fileURLWithPath: "/dev/null") }
    func signedURL(bucket: MediaBucket, path: String) async throws -> URL { throw WaypointsError.offline }
}

private func env(_ s: PreviewStore, media: any MediaStore) -> AppEnvironment {
    AppEnvironment(auth: s, profiles: s, garage: s, friends: s, meets: s, reports: s, teams: s, messages: s, posts: s,
                   showdown: s, market: s, spots: s, roads: s, progress: s, media: media,
                   realtime: PreviewRealtimeService(), location: PreviewLocationService(), gateway: s,
                   catalog: PreviewVehicleCatalogService(), safety: s, router: PreviewRouter(), activity: PreviewActivity(), guides: s)
}

@MainActor
@Suite(.serialized) struct ChatViewTests {
    @Test func routesResolveAndRender() async {
        let registry = FeatureRegistry()
        MessagingFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.presentation(for: .channel(PreviewSeed.channels[0].id)) == .push(tab: .teams))
        #expect(registry.routes[.channel]?.view(.settings) == nil)
        #expect(registry.routes[.thread]?.view(.settings) == nil)
        let n = await renderRegistered(registry, routes: [.channel(PreviewSeed.channels[0].id),
                                                          .thread(PreviewSeed.dmWithDevon.id, draft: "Hi"),
                                                          .thread(PreviewSeed.dmWithDevon.id)], seconds: 0.5)
        #expect(n == 3)
    }

    @Test func aRichThreadRenders() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        // A listing thread with a photo, a reaction, a muted person, and a deleted message.
        let listing = PreviewSeed.listings[1]
        let thread = try await env.messages.openThread(with: listing.sellerID, listing: listing.id)
        let photo = try await env.messages.send("", attachmentPath: "x/photo.jpg", to: .thread(thread.id))
        let gone = try await env.messages.send("oops", attachmentPath: nil, to: .thread(thread.id))
        try await env.messages.delete(gone.id)
        try await env.messages.setReaction(.fire, on: photo.id, to: true)
        try await env.messages.setMute(.user(listing.sellerID), for: .week)
        await render(NavigationStack { ChatView(env: env, target: .thread(thread.id)) }, for: 0.6)

        let model = ChatModel(env: env, target: .thread(thread.id))
        await model.load()
        #expect(model.listing?.id == listing.id)
        #expect(model.isMuted(.user(listing.sellerID)))
        #expect(model.items.contains { $0.message.deletedAt != nil })
        #expect(model.reactions[photo.id]?.first?.mine == true)
        // A channel with mentions and team roles.
        try await env.messages.setMute(.channel(PreviewSeed.channels[0].id), for: .untilTurnedOn)
        await render(NavigationStack { ChatView(env: env, target: .channel(PreviewSeed.channels[0].id), draft: "@j") }, for: 0.6)
    }

    @Test func unknownTargetsShowTheirFallbacks() async {
        let env = PreviewEnvironment.make()
        await render(NavigationStack { ChatView(env: env, target: .channel(ChannelID())) }, for: 0.3)
        await render(NavigationStack { ChatView(env: PreviewEnvironment.make(signedIn: false), target: .thread(ThreadID())) }, for: 0.3)
        let model = ChatModel(env: PreviewEnvironment.make(signedIn: false), target: .thread(ThreadID()))
        await model.load()
        #expect(model.loadFailed)
        #expect(await model.send("hi") == false)
    }

    @Test func attachmentsLoadOrOfferRetry() async {
        let ok = AttachmentLoader()
        await ok.load(PreviewEnvironment.make(), path: "a/b.jpg")
        #expect(ok.url != nil && !ok.failed)
        let failing = env(PreviewStore(), media: FailingMedia())
        let bad = AttachmentLoader()
        await bad.load(failing, path: "a/b.jpg")
        #expect(bad.url == nil && bad.failed)

        for e in [PreviewEnvironment.make(), failing] {
            await render(AttachmentImage(env: e, path: "a/b.jpg") {}, for: 0.1)
            await render(AttachmentZoom(env: e, path: "a/b.jpg"), for: 0.1)
        }
    }

    @Test func loadOlderPagesBackAndStops() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let target = MessageTarget.channel(PreviewSeed.channels[0].id)
        let before = try await env.messages.messages(in: target, before: nil, limit: 1000).count
        for i in 0..<(Chat.pageSize + 5 - before) {
            await store.insertMessage(Message(id: MessageID(raw: 10_000 + Int64(i)), target: target, authorID: PreviewSeed.jae,
                                              body: "old \(i)", createdAt: .now.addingTimeInterval(-86_400 * 3 - Double(i))))
        }
        let model = ChatModel(env: env, target: target)
        await model.load()
        #expect(!model.reachedStart)
        #expect(model.items.count == Chat.pageSize)
        await model.loadOlder()
        #expect(model.reachedStart)
        #expect(model.items.count == Chat.pageSize + 5)
        #expect(model.restore != nil)
        // Nothing more to load.
        await model.loadOlder()
        #expect(model.items.count == Chat.pageSize + 5)
    }

    @Test func reactionFailureRefetches() async throws {
        let model = ChatModel(env: PreviewEnvironment.make(signedIn: false), target: .thread(PreviewSeed.dmWithDevon.id))
        model.toggle(.heart, on: MessageID(raw: 1))
        #expect(model.reactions[MessageID(raw: 1)]?.first?.mine == true)
        #expect(await until { model.error != nil })
    }

    @Test func muteFailureShowsTheError() async {
        let model = ChatModel(env: PreviewEnvironment.make(signedIn: false), target: .thread(PreviewSeed.dmWithDevon.id))
        #expect(await model.setMute(.thread(PreviewSeed.dmWithDevon.id), .week) == false)
        #expect(model.error != nil)
    }
}

extension PreviewStore {
    func insertMessage(_ m: Message) { messages.append(m) }
}
