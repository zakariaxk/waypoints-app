import Core
import DesignSystem
import SwiftUI

/// Route `post`: one post on its own, with the same overlay and overflow as the pager.
struct SinglePost: View {
    let env: AppEnvironment
    let registry: FeatureRegistry
    let postID: PostID
    @State private var model: FeedModel
    @State private var pool = PlayerPool()
    @State private var comments: Post?
    @State private var overflow: Post?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(env: AppEnvironment, registry: FeatureRegistry, postID: PostID) {
        self.env = env; self.registry = registry; self.postID = postID
        _model = State(initialValue: FeedModel(env: env))
    }

    var body: some View {
        Group {
            if let p = model.posts.first, let path = p.videoPath {
                let url = env.media.publicURL(bucket: .posts, path: path)
                VideoPage(model: model, post: p, player: pool.player(for: 0, url: url),
                          pool: pool, comments: { comments = p }, overflow: { overflow = p }, retry: { pool.retry(0, url: url) })
                    .onAppear { pool.play(0) }
                    .onDisappear { pool.pauseAll() }
                    .ignoresSafeArea(edges: .top)
            } else if let p = model.posts.first {
                PhotoPage(model: model, post: p, comments: { comments = p }, overflow: { overflow = p })
                    .ignoresSafeArea(edges: .top)
            } else if failed {
                ErrorState(Text("Couldn't load this post.", bundle: .module)) { Task { await load() } }
            } else {
                SkeletonBlock(height: Size.row * 8)
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .toast($model.toast)
        .sheet(item: $comments) { p in
            Comments(env: env, registry: registry, post: p) { model.adjustComments(of: p.id, by: $0) }
        }
        .postMenu(model: model, post: $overflow) { dismiss() }
        .task { await load() }
    }

    private func load() async {
        failed = false
        failed = !(await model.loadOne(postID))
    }
}
