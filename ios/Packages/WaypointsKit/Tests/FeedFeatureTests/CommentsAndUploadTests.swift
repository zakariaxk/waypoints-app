import AVFoundation
import Foundation
import Testing
@testable import Core
@testable import FeedFeature

@MainActor
@Suite struct CommentsModelTests {
    let env = PreviewEnvironment.make()

    func post(by author: UserID? = nil) async throws -> Post {
        let items = try await env.posts.forYou(after: nil, limit: 50).items
        return try #require(items.first { author == nil ? $0.authorID != PreviewSeed.me : $0.authorID == author })
    }

    @Test func loadsCommentsAndTheirAuthors() async throws {
        let p = try await post()
        let model = CommentsModel(env: env, post: p)
        await model.load()
        let expected = try await env.posts.comments(on: p.id)
        #expect(model.loaded && model.error == nil)
        #expect(model.comments.map(\.id) == expected.map(\.id))
        for c in model.comments { #expect(model.authors[c.authorID] != nil) }
    }

    @Test func sendPostsAndReloads() async throws {
        let model = CommentsModel(env: env, post: try await post())
        await model.load()
        let before = model.comments.count
        #expect(await model.send("Clean swap"))
        #expect(model.comments.count == before + 1)
        #expect(model.comments.last?.body == "Clean swap")
        #expect(!model.sending && model.error == nil)
        #expect(await model.send("") == false)
        #expect(model.comments.count == before + 1)
    }

    @Test func aFailedSendKeepsTheErrorAndReportsFalse() async throws {
        let model = CommentsModel(env: env, post: try await post())
        #expect(await model.send(String(repeating: "x", count: CommentsModel.limit + 1)) == false)
        #expect(model.error != nil)
    }

    @Test func theThirtyFirstCommentInAnHourIsRateLimited() async throws {
        let model = CommentsModel(env: env, post: try await post())
        for i in 0..<30 { #expect(await model.send("Comment \(i)")) }
        #expect(await model.send("One more") == false)
        #expect(model.error == FeedCopy.rateLimited)
    }

    @Test func deleteRulesFollowAuthorship() async throws {
        let theirs = try await post()
        let model = CommentsModel(env: env, post: theirs)
        #expect(await model.send("Mine"))
        let mine = try #require(model.comments.last)
        #expect(model.canDelete(mine))
        if let other = model.comments.first(where: { $0.authorID != PreviewSeed.me }) {
            #expect(model.canDelete(other) == false)
            #expect(await model.delete(other) == false)
            #expect(model.error != nil)
        }
        #expect(await model.delete(mine))
        #expect(!model.comments.contains { $0.id == mine.id })
        #expect(model.error == nil)
        // On your own post every comment is yours to delete.
        let own = try await env.posts.createPost(photoPost("Mine"))
        let ownModel = CommentsModel(env: env, post: own)
        await ownModel.load()
        #expect(ownModel.canDelete(PostComment(postID: own.id, authorID: PreviewSeed.devon, body: "Nice")))
    }

    @Test func reportedCommentsAndBlockedAuthorsLeave() async throws {
        let p = try await post()
        let model = CommentsModel(env: env, post: p)
        await model.load()
        guard let c = model.comments.first(where: { $0.authorID != PreviewSeed.me }) else { return }
        try await env.safety.report(ContentRef(kind: .comment, id: c.id.description), reason: .spam, note: nil)
        await model.load()
        #expect(!model.comments.contains { $0.id == c.id })
        await model.block(c.authorID)
        #expect(!model.comments.contains { $0.authorID == c.authorID })
        await model.block(PreviewSeed.me)
        #expect(model.error != nil)
    }
}

@MainActor
@Suite struct UploaderTests {
    @Test func photosUploadInOrderCappedAtSix() async throws {
        let env = PreviewEnvironment.make()
        let uploader = Uploader(env: env)
        let photos = (0..<(Post.maxPhotos + 1)).map { Data([UInt8($0)]) }
        await uploader.upload(photos: photos, caption: "Garage day", car: nil, meet: nil)
        #expect(uploader.toast != nil && uploader.retry == nil)
        let mine = try await env.posts.posts(by: PreviewSeed.me)
        let post = try #require(mine.first { $0.caption == "Garage day" })
        #expect(post.photoPaths.count == Post.maxPhotos)
        #expect(post.posterPath == post.photoPaths[0])
        #expect(post.videoPath == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(uploader.progress == nil)
    }

    @Test func noPhotosDoesNothing() async throws {
        let env = PreviewEnvironment.make()
        let uploader = Uploader(env: env)
        let before = try await env.posts.posts(by: PreviewSeed.me).count
        await uploader.upload(photos: [], caption: "Nothing", car: nil, meet: nil)
        #expect(uploader.toast == nil && uploader.progress == nil)
        #expect(try await env.posts.posts(by: PreviewSeed.me).count == before)
    }

    @Test func aFailedUploadOffersRetry() async throws {
        let uploader = Uploader(env: PreviewEnvironment.make(signedIn: false))
        await uploader.upload(photos: [Data([1])], caption: "Offline", car: nil, meet: nil)
        #expect(uploader.retry != nil)
        #expect(uploader.toast != nil)
        #expect(uploader.progress == nil)
    }
}

@MainActor
@Suite struct PlayerPoolTests {
    let url = URL(fileURLWithPath: "/tmp/none.mp4")

    @Test func keepsAtMostThreeNeighbouringPlayers() {
        let pool = PlayerPool()
        for i in 0..<10 {
            _ = pool.player(for: i, url: url)
            #expect(pool.players.count <= 3)
            #expect(pool.players.keys.allSatisfy { abs($0 - i) <= 1 })
        }
        let a = pool.player(for: 9, url: url)
        #expect(pool.player(for: 9, url: url) === a)
        pool.reset()
        #expect(pool.players.isEmpty)
    }

    @Test func playTracksTheActivePage() {
        let pool = PlayerPool()
        _ = pool.player(for: 0, url: url)
        pool.play(0)
        #expect(pool.active == 0)
        pool.pauseAll()
        #expect(pool.active == nil)
        #expect(pool.players.values.allSatisfy { $0.rate == 0 })
    }

    @Test func unmutingOnceHoldsForTheSession() {
        let pool = PlayerPool()
        pool.muted = false
        let next = PlayerPool()
        #expect(next.muted == false)
        #expect(next.player(for: 0, url: url).isMuted == false)
        next.muted = true
        #expect(PlayerPool().muted)
    }
}
