import AVFoundation
import Core
import SwiftUI
import Testing
@testable import FeedFeature

/// A FeedMode the way Showdown plugs in, so the extra-mode branch of F1 runs.
private struct TestMode: FeedMode {
    var id: String { "test" }
    var title: String { "Test" }
    var order: Int { 1 }
    @MainActor func view() -> AnyView { AnyView(Text(verbatim: "test mode")) }
}

@MainActor
@Suite(.serialized) struct FeedViewTests {
    @Test func everyRegisteredScreenRenders() async throws {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        FeedFeature.register(in: registry, env: env)
        #expect(registry.availableTabs == [.feed])
        #expect(registry.presentation(for: .post(PostID())) == .push(tab: .feed))
        #expect(registry.presentation(for: .compose(road: PreviewSeed.roads[0].id)) == .sheet)
        #expect(Set(registry.debugScreens.keys) == ["comments", "feed/following", "compose"])
        // Routes of the wrong kind never resolve.
        #expect(registry.routes[.post]?.view(.settings) == nil)
        #expect(registry.routes[.compose]?.view(.settings) == nil)
        let n = await renderRegistered(registry, routes: [.post(PreviewSeed.posts[0].id), .compose(road: PreviewSeed.roads[0].id)])
        #expect(n == 6)
    }

    @Test func homeRendersEachModeAndTheUploadStates() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        registry.registerFeedMode(TestMode())
        let uploader = Uploader(env: env)
        await render(FeedHome(env: env, registry: registry, uploader: uploader))
        await render(FeedHome(env: env, registry: registry, uploader: uploader, mode: "test"))
        uploader.progress = 0.4
        await render(FeedHome(env: env, registry: registry, uploader: uploader, mode: FeedHome.following))
        uploader.progress = nil
        var retried = false
        uploader.retry = { retried = true }
        await render(FeedHome(env: env, registry: registry, uploader: uploader))
        uploader.retry?()
        #expect(retried)
    }

    @Test func pagerRendersEveryState() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        func pager(_ m: FeedModel) -> some View { Pager(model: m, registry: registry, switchToForYou: {}, post: {}) }

        let loading = FeedModel(env: env)
        loading.loading = true
        await render(pager(loading), for: 0.1)

        for followingOnly in [false, true] {
            let empty = FeedModel(env: env, followingOnly: followingOnly)
            empty.loaded = true
            await render(pager(empty), for: 0.1)
        }
        let failed = FeedModel(env: env)
        failed.loaded = true
        failed.failed = true
        await render(pager(failed), for: 0.1)
        let offline = FeedModel(env: env)
        offline.loaded = true
        offline.offline = true
        await render(pager(offline), for: 0.1)

        let full = FeedModel(env: env)
        await full.refresh()
        #expect(!full.posts.isEmpty)
        await render(pager(full))
    }

    @Test func videoAndTaggedPostsRender() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let tagged = try await env.posts.createPost(NewPost(carID: PreviewSeed.cars[0].id, roadID: PreviewSeed.roads[0].id,
                                                            videoPath: "v/1.mp4", posterPath: "v/1.jpg", caption: "Tagged", durationMs: 4000))
        let model = FeedModel(env: env)
        await model.refresh()
        #expect(model.posts.contains { $0.id == tagged.id })
        #expect(model.roads[PreviewSeed.roads[0].id] != nil)

        let pool = PlayerPool()
        let url = env.media.publicURL(bucket: .posts, path: "v/1.mp4")
        let player = pool.player(for: 0, url: url)
        await render(VideoPage(model: model, post: tagged, player: player, pool: pool, comments: {}, overflow: {}, retry: {}))
        await render(PhotoPage(model: model, post: PreviewSeed.posts[0], comments: {}, overflow: {}))
        // Someone else's post shows Follow when not followed.
        let other = model.posts.first { $0.authorID != PreviewSeed.me }!
        model.following[other.authorID] = false
        await render(PostOverlay(model: model, post: other, comments: {}))
        // The single-post screen plays a video post.
        await render(SinglePost(env: env, registry: FeatureRegistry(), postID: tagged.id))
        pool.reset()
    }

    @Test func singlePostShowsTheErrorForAGonePost() async {
        let env = PreviewEnvironment.make()
        await render(NavigationStack { SinglePost(env: env, registry: FeatureRegistry(), postID: PostID()) })
        let model = FeedModel(env: env)
        #expect(await model.loadOne(PostID()) == false)
    }

    @Test func commentsAndComposerRender() async {
        let env = PreviewEnvironment.make()
        await render(Comments(env: env, registry: FeatureRegistry(), post: PreviewSeed.posts[0]))
        await render(PostVideo(env: env, uploader: Uploader(env: env), road: PreviewSeed.roads[0].id))
        await render(PostVideo(env: env, uploader: Uploader(env: env)))
        // Signed out: no cars or meets to tag, nothing crashes.
        let out = PreviewEnvironment.make(signedIn: false)
        await render(PostVideo(env: out, uploader: Uploader(env: out)))
    }

    @Test func aVideoThatCannotExportIsKeptAsADraftWithRetry() async throws {
        let env = PreviewEnvironment.make()
        let uploader = Uploader(env: env)
        let bogus = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")
        try Data("not a video".utf8).write(to: bogus)
        uploader.post(video: bogus, poster: Data([1, 2, 3]), caption: "x", car: nil, meet: nil, duration: 10)
        #expect(uploader.progress == 0)
        // A second post while one is in flight is ignored.
        uploader.post(video: bogus, poster: Data(), caption: "y", car: nil, meet: nil, duration: 1)
        #expect(await until { uploader.retry != nil })
        #expect(uploader.progress == nil)
        #expect(uploader.toast != nil)
        let draft = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "drafts").appending(path: bogus.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: draft.path))
        try? FileManager.default.removeItem(at: draft)
        try? FileManager.default.removeItem(at: bogus)
    }

    @Test func exportRejectsAFileWithoutVideo() async throws {
        let bogus = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")
        try Data("nope".utf8).write(to: bogus)
        await #expect(throws: (any Error).self) { _ = try await Uploader.export(bogus) }
        try? FileManager.default.removeItem(at: bogus)
    }

    @Test func playerLayerHostsThePlayer() async {
        let player = AVPlayer()
        await render(PlayerLayerView(player: player).frame(width: 100, height: 100), for: 0.05)
    }

    @Test func retryReplacesTheItemOfAKnownPlayerOnly() {
        let pool = PlayerPool()
        let url = URL(fileURLWithPath: "/dev/null")
        pool.retry(3, url: url)   // unknown index: nothing to retry
        #expect(pool.players[3] == nil)
        let p = pool.player(for: 0, url: url)
        let before = p.currentItem
        pool.retry(0, url: url)
        #expect(p.currentItem !== before)
        pool.reset()
        #expect(pool.players.isEmpty)
    }
}
