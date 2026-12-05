import AVFoundation
import Foundation
import Testing
@testable import Core
@testable import FeedFeature

/// Waits for fire-and-forget work (optimistic writes, hide calls) to land.
@MainActor
func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

func photoPost(_ caption: String) -> NewPost {
    NewPost(carID: nil, meetID: nil, videoPath: nil, photoPaths: ["p/1.jpg"], posterPath: "p/1.jpg", caption: caption, durationMs: 0)
}

@MainActor
@Suite struct FeedModelTests {
    let env = PreviewEnvironment.make()

    @Test func refreshLoadsEveryVisiblePostWithItsLookups() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let expected = try await env.posts.forYou(after: nil, limit: FeedModel.pageSize).items
        #expect(!model.posts.isEmpty)
        #expect(model.posts.map(\.id) == expected.map(\.id))
        #expect(Set(model.posts.map(\.id)).count == model.posts.count)
        #expect(model.loaded && !model.loading && !model.failed && !model.offline)
        #expect(model.me == PreviewSeed.me)
        for p in model.posts {
            #expect(model.authors[p.authorID] != nil)
            #expect(model.following[p.authorID] != nil)
            if let car = p.carID { #expect(model.cars[car] != nil) }
        }
        #expect(model.exhausted == (model.next == nil))
    }

    @Test func moreAppendsWithoutDuplicatesAndStopsWhenExhausted() async throws {
        for i in 0..<FeedModel.pageSize { try await env.posts.createPost(photoPost("Run \(i)")) }
        let model = FeedModel(env: env)
        await model.refresh()
        #expect(model.posts.count == FeedModel.pageSize)
        #expect(!model.exhausted)
        while !model.exhausted { await model.more() }
        let count = model.posts.count
        #expect(count > FeedModel.pageSize)
        #expect(Set(model.posts.map(\.id)).count == count)
        await model.more()
        #expect(model.posts.count == count)
    }

    @Test func reportedPostsAndAuthorsStayHidden() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let post = try #require(model.posts.first)
        try await env.safety.report(ContentRef(kind: .post, id: post.id.description), reason: .spam, note: nil)
        await model.refresh()
        #expect(!model.posts.contains { $0.id == post.id })
        let other = try #require(model.posts.first { $0.authorID != PreviewSeed.me })
        try await env.safety.report(.user(other.authorID), reason: .harassment, note: nil)
        await model.refresh()
        #expect(!model.posts.contains { $0.authorID == other.authorID })
    }

    @Test func followingShowsOnlyPeopleYouFollow() async throws {
        let model = FeedModel(env: env, followingOnly: true)
        await model.refresh()
        for p in model.posts { #expect(try await env.posts.isFollowing(p.authorID)) }
        let all = FeedModel(env: env)
        await all.refresh()
        let stranger = try #require(all.posts.first { all.following[$0.authorID] == false && $0.authorID != PreviewSeed.me })
        all.follow(stranger.authorID)
        #expect(all.following[stranger.authorID] == true)
        #expect(await eventually { (try? await env.posts.isFollowing(stranger.authorID)) == true })
        await model.refresh()
        #expect(model.posts.contains { $0.authorID == stranger.authorID })
    }

    @Test func likeIsOptimisticAndPersists() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let post = try #require(model.posts.first { !$0.likedByMe })
        model.toggleLike(post)
        let liked = try #require(model.posts.first { $0.id == post.id })
        #expect(liked.likedByMe && liked.likeCount == post.likeCount + 1)
        #expect(await eventually { (try? await env.posts.post(post.id))?.likedByMe == true })
        model.toggleLike(liked)
        let back = try #require(model.posts.first { $0.id == post.id })
        #expect(!back.likedByMe && back.likeCount == post.likeCount)
        #expect(await eventually { (try? await env.posts.post(post.id))?.likedByMe == false })
    }

    @Test func likeRollsBackWhenTheServerRefuses() async throws {
        let model = FeedModel(env: env)
        // Not on the server: `like` throws notFound.
        let ghost = Post(authorID: PreviewSeed.devon, videoPath: nil, photoPaths: ["x.jpg"], posterPath: "x.jpg",
                         durationMs: 0, likeCount: 3)
        model.posts = [ghost]
        model.toggleLike(ghost)
        #expect(model.posts[0].likedByMe && model.posts[0].likeCount == 4)
        #expect(await eventually { !model.posts[0].likedByMe })
        #expect(model.posts[0].likeCount == 3)
    }

    @Test func notInterestedLeavesAtOnceAndOnTheServer() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let post = try #require(model.posts.first { $0.authorID != PreviewSeed.me })
        model.notInterested(post)
        #expect(!model.posts.contains { $0.id == post.id })
        #expect(await eventually {
            (try? await env.posts.forYou(after: nil, limit: 100))?.items.contains { $0.id == post.id } == false
        })
    }

    @Test func deleteOnlyYourOwnPost() async throws {
        let mine = try await env.posts.createPost(photoPost("Fresh alignment"))
        let model = FeedModel(env: env)
        await model.refresh()
        #expect(model.posts.contains { $0.id == mine.id })
        #expect(await model.delete(mine))
        #expect(!model.posts.contains { $0.id == mine.id })
        #expect(model.toast == nil)
        let theirs = try #require(model.posts.first { $0.authorID != PreviewSeed.me })
        #expect(await model.delete(theirs) == false)
        #expect(model.posts.contains { $0.id == theirs.id })
        #expect(model.toast != nil)
    }

    @Test func blockRemovesEveryPostByThatAuthor() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let author = try #require(model.posts.first { $0.authorID != PreviewSeed.me }).authorID
        #expect(await model.block(author))
        #expect(!model.posts.contains { $0.authorID == author })
        #expect(await model.block(PreviewSeed.me) == false)
        #expect(model.toast != nil)
    }

    @Test func captionIsCutTo150AndOnlyTheOwnerCanSave() async throws {
        let mine = try await env.posts.createPost(photoPost("Old"))
        let model = FeedModel(env: env)
        await model.refresh()
        let long = String(repeating: "a", count: 200)
        #expect(await model.saveCaption(long, of: mine))
        #expect(model.posts.first { $0.id == mine.id }?.caption.count == FeedModel.captionLimit)
        #expect(try await env.posts.post(mine.id).caption.count == FeedModel.captionLimit)
        let theirs = try #require(model.posts.first { $0.authorID != PreviewSeed.me })
        #expect(await model.saveCaption("Mine now", of: theirs) == false)
        #expect(model.posts.first { $0.id == theirs.id }?.caption == theirs.caption)
        #expect(model.toast != nil)
    }

    @Test func commentCountNeverGoesNegative() async throws {
        let model = FeedModel(env: env)
        await model.refresh()
        let post = try #require(model.posts.first)
        model.adjustComments(of: post.id, by: 1)
        #expect(model.posts[0].commentCount == post.commentCount + 1)
        model.adjustComments(of: post.id, by: -(post.commentCount + 5))
        #expect(model.posts[0].commentCount == 0)
        model.adjustComments(of: PostID(), by: 1) // unknown id: no change, no crash
        #expect(model.posts[0].commentCount == 0)
    }

    @Test func loadOneRefusesGoneAndReportedPosts() async throws {
        let model = FeedModel(env: env)
        let post = try #require(try await env.posts.forYou(after: nil, limit: 1).items.first)
        #expect(await model.loadOne(post.id))
        #expect(model.posts.map(\.id) == [post.id])
        #expect(model.authors[post.authorID] != nil)
        #expect(await FeedModel(env: env).loadOne(PostID()) == false)
        try await env.safety.report(ContentRef(kind: .post, id: post.id.description), reason: .spam, note: nil)
        #expect(await FeedModel(env: env).loadOne(post.id) == false)
    }

    @Test func signedOutFeedFailsInsteadOfLookingEmpty() async {
        let model = FeedModel(env: PreviewEnvironment.make(signedIn: false))
        await model.refresh()
        #expect(model.posts.isEmpty)
        #expect(model.failed && model.loaded && !model.loading)
    }

    @Test func hidesMatchesPostAndAuthor() throws {
        let post = try #require(PreviewSeed.posts.first)
        #expect(Set<ContentRef>().hides(post) == false)
        #expect(Set([ContentRef(kind: .post, id: post.id.description)]).hides(post))
        #expect(Set([ContentRef.user(post.authorID)]).hides(post))
        #expect(Set([ContentRef(kind: .comment, id: post.id.description)]).hides(post) == false)
    }
}
