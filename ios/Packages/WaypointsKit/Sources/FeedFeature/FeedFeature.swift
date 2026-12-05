import Core
import DesignSystem
import SwiftUI

/// The Feed tab (plan 10.5 F1–F3), extra modes from `FeedMode` providers (Showdown), route `post`.
public enum FeedFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        let uploader = Uploader(env: env)
        registry.registerTab(.feed) { AnyView(FeedHome(env: env, registry: registry, uploader: uploader)) }
        registry.registerRoute(.post, presentation: .push(tab: .feed)) { route in
            guard case let .post(id) = route else { return nil }
            return AnyView(SinglePost(env: env, registry: registry, postID: id))
        }
        // FEED-12: "Post it" on a road opens the composer with the road attached.
        registry.registerRoute(.compose, presentation: .sheet) { route in
            guard case let .compose(road) = route else { return nil }
            return AnyView(PostVideo(env: env, uploader: uploader, road: road))
        }
        #if DEBUG
        registry.registerDebugScreen("comments") { AnyView(DebugComments(env: env, registry: registry)) }
        registry.registerDebugScreen("feed/following") {
            AnyView(FeedHome(env: env, registry: registry, uploader: uploader, mode: FeedHome.following))
        }
        registry.registerDebugScreen("compose") { AnyView(PostVideo(env: env, uploader: uploader)) }
        #endif
    }
}

enum FeedCopy {
    /// SAFE-9: shown when the server refuses with `rateLimited`.
    static let rateLimited = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module)
}

extension Set<ContentRef> {
    /// SAFE-3: a post or its author the user reported stays hidden for them.
    func hides(_ post: Post) -> Bool {
        contains(ContentRef(kind: .post, id: post.id.description)) || contains(.user(post.authorID))
    }

    func hides(_ comment: PostComment) -> Bool {
        contains(ContentRef(kind: .comment, id: comment.id.description)) || contains(.user(comment.authorID))
    }
}

#if DEBUG
/// `waypoints://debug/comments`: F2 over the first For you post.
private struct DebugComments: View {
    let env: AppEnvironment
    let registry: FeatureRegistry
    @State private var post: Post?

    var body: some View {
        Group {
            if let post { Comments(env: env, registry: registry, post: post) } else { Color.tarmac.ignoresSafeArea() }
        }
        .task { post = (try? await env.posts.forYou(after: nil, limit: 1))?.items.first }
    }
}
#endif
