import Core
import DesignSystem
import SwiftUI

/// One feed (Following or For you, FEED-2) and the lookups its overlay shows, plus the post
/// actions the pager and the single-post screen share (FEED-4, FEED-5, FEED-10, FEED-13).
@MainActor
@Observable
final class FeedModel {
    let env: AppEnvironment
    var posts: [Post] = []
    var authors: [UserID: Profile] = [:]
    var following: [UserID: Bool] = [:]
    var cars: [CarID: Car] = [:]
    var meets: [MeetID: Meet] = [:]
    var roads: [RoadID: Road] = [:]
    var next: PageCursor?
    var loading = false
    var failed = false
    var offline = false
    var exhausted = false
    var loaded = false
    var me: UserID?
    var toast: ToastMessage?
    /// Following reads `follows`; For you reads `feed_for_you` (FEED-2).
    let followingOnly: Bool

    static let pageSize = 10

    init(env: AppEnvironment, followingOnly: Bool = false) { self.env = env; self.followingOnly = followingOnly }

    func refresh() async {
        guard !loading else { return }
        next = nil
        exhausted = false
        await load(replacing: true)
    }

    func more() async {
        guard !loading, !exhausted else { return }
        await load(replacing: false)
    }

    private func load(replacing: Bool) async {
        loading = true
        defer { loaded = true; loading = false }
        me = await env.auth.currentSession()?.userID
        let page: Page<Post>
        do {
            page = followingOnly
                ? try await env.posts.followingFeed(after: next, limit: Self.pageSize)
                : try await env.posts.forYou(after: next, limit: Self.pageSize)
        } catch is CancellationError {
            return
        } catch {
            if case WaypointsError.offline = error { offline = true } else { failed = true }
            return
        }
        let hidden = (try? await env.safety.reportedTargets()) ?? []
        if replacing { posts = [] }
        let seen = Set(posts.map(\.id))
        posts += page.items.filter { !seen.contains($0.id) && !hidden.hides($0) }
        next = page.next
        exhausted = page.next == nil
        failed = false
        offline = false
        await resolve(page.items)
    }

    /// The single-post screen: false when it is gone, unreadable, or reported (SAFE-3).
    func loadOne(_ id: PostID) async -> Bool {
        me = await env.auth.currentSession()?.userID
        guard let p = try? await env.posts.post(id) else { return false }
        let hidden = (try? await env.safety.reportedTargets()) ?? []
        guard !hidden.hides(p) else { return false }
        posts = [p]
        await resolve([p])
        return true
    }

    /// Authors, follow state, and tagged cars, meets, and roads not already known.
    func resolve(_ items: [Post]) async {
        let missing = Set(items.map(\.authorID)).filter { authors[$0] == nil }
        for p in (try? await env.profiles.profiles(Array(missing))) ?? [] { authors[p.userID] = p }
        for a in missing where following[a] == nil { following[a] = (try? await env.posts.isFollowing(a)) ?? false }
        for id in Set(items.compactMap(\.carID)) where cars[id] == nil { cars[id] = try? await env.garage.car(id) }
        for id in Set(items.compactMap(\.meetID)) where meets[id] == nil { meets[id] = try? await env.meets.meet(id) }
        for id in Set(items.compactMap(\.roadID)) where roads[id] == nil { roads[id] = try? await env.roads.road(id) }
    }

    /// Optimistic; a failure puts the like back as it was.
    func toggleLike(_ post: Post) {
        guard let i = posts.firstIndex(where: { $0.id == post.id }) else { return }
        posts[i].likedByMe.toggle()
        posts[i].likeCount += posts[i].likedByMe ? 1 : -1
        let liked = posts[i].likedByMe
        Task {
            do {
                if liked { try await env.posts.like(post.id) } else { try await env.posts.unlike(post.id) }
            } catch {
                guard let i = posts.firstIndex(where: { $0.id == post.id }), posts[i].likedByMe == liked else { return }
                posts[i].likedByMe = !liked
                posts[i].likeCount += liked ? -1 : 1
            }
        }
    }

    func follow(_ user: UserID) {
        following[user] = true
        Task {
            do { try await env.posts.follow(user) } catch { following[user] = false }
        }
    }

    func adjustComments(of id: PostID, by delta: Int) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].commentCount = max(0, posts[i].commentCount + delta)
    }

    // MARK: Overflow actions

    /// FEED-5: gone from this feed at once; the server keeps it out of later pages.
    func notInterested(_ post: Post) {
        posts.removeAll { $0.id == post.id }
        Task { try? await env.posts.hidePost(post.id) }
    }

    /// FEED-10. Returns whether the post is gone.
    @discardableResult
    func delete(_ post: Post) async -> Bool {
        do {
            try await env.posts.deletePost(post.id)
            posts.removeAll { $0.id == post.id }
            return true
        } catch {
            toast = ToastMessage(Text("Couldn't delete it. Check your connection and try again.", bundle: .module))
            return false
        }
    }

    /// Every post by a blocked author leaves the feed. Returns whether the block landed.
    @discardableResult
    func block(_ author: UserID) async -> Bool {
        do {
            try await env.safety.block(author)
            posts.removeAll { $0.authorID == author }
            return true
        } catch {
            toast = ToastMessage(Text("Couldn't block them. Check your connection and try again.", bundle: .module))
            return false
        }
    }

    static let captionLimit = 150

    /// FEED-13: the owner's new caption, cut to 150 and checked by SafetyKit first (SAFE-4).
    @discardableResult
    func saveCaption(_ draft: String, of post: Post) async -> Bool {
        let caption = String(draft.prefix(Self.captionLimit))
        if case .blocked = await env.safety.check(caption) {
            toast = ToastMessage(Text("That caption can't be saved.", bundle: .module))
            return false
        }
        do {
            let updated = try await env.posts.updateCaption(post.id, caption: caption)
            if let i = posts.firstIndex(where: { $0.id == post.id }) { posts[i] = updated }
            return true
        } catch {
            toast = ToastMessage(Text("Couldn't save the caption. Try again.", bundle: .module))
            return false
        }
    }
}
