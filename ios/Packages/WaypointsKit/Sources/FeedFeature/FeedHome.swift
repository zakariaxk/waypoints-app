import Core
import DesignSystem
import SwiftUI

// MARK: F1

struct FeedHome: View {
    static let following = "following"
    static let forYou = "foryou"

    let env: AppEnvironment
    let registry: FeatureRegistry
    let uploader: Uploader
    @State private var mode: String
    @State private var forYouFeed: FeedModel
    @State private var followingFeed: FeedModel
    @State private var posting = false

    init(env: AppEnvironment, registry: FeatureRegistry, uploader: Uploader, mode: String = FeedHome.forYou) {
        self.env = env; self.registry = registry; self.uploader = uploader
        _mode = State(initialValue: mode)
        _forYouFeed = State(initialValue: FeedModel(env: env))
        _followingFeed = State(initialValue: FeedModel(env: env, followingOnly: true))
    }

    private var model: FeedModel { mode == Self.following ? followingFeed : forYouFeed }

    private var options: [(value: String, title: LocalizedStringKey)] {
        [(Self.following, "Following"), (Self.forYou, "For you")] + registry.feedModes.prefix(1).map { ($0.id, LocalizedStringKey($0.title)) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let extra = registry.feedModes.first(where: { $0.id == mode }) {
                extra.view().padding(.top, Size.row)
            } else {
                Pager(model: model, registry: registry, switchToForYou: { mode = Self.forYou }, post: { posting = true })
                    .id(mode)
            }
            SegmentedSwitch(selection: $mode, options: options, bundle: .module).fixedSize()
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    IconButton(Symbol.add, label: "Post", bundle: .module, style: .overMap) { posting = true }
                }
                // The mode switch sits on top; read it before the pager's post content.
                .accessibilitySortPriority(1)
                .padding(.horizontal, Space.s12)
                .padding(.top, Space.s8)
            if let progress = uploader.progress {
                ProgressView(value: progress).tint(.sodium).padding(.top, Size.row).padding(.horizontal, Space.margin)
            } else if let retry = uploader.retry {
                HStack(spacing: Space.s8) {
                    Text("Couldn't post.", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    QuietButton("Try again", bundle: .module) { retry() }
                    QuietButton("Discard", bundle: .module) { uploader.retry = nil }
                }
                .padding(.horizontal, Space.s16)
                .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r12))
                .padding(.top, Size.row + Space.s8)
                .padding(.horizontal, Space.margin)
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toast(Binding(get: { uploader.toast }, set: { uploader.toast = $0 }))
        .sheet(isPresented: $posting) { PostVideo(env: env, uploader: uploader) }
        .task(id: mode) { if registry.feedModes.allSatisfy({ $0.id != mode }) && model.posts.isEmpty { await model.refresh() } }
    }
}

struct Pager: View {
    @Bindable var model: FeedModel
    let registry: FeatureRegistry
    let switchToForYou: () -> Void
    let post: () -> Void
    @State private var pool = PlayerPool()
    @State private var current: Int? = 0
    @State private var commentsFor: Post?
    @State private var overflow: Post?

    var body: some View {
        Group {
            if model.posts.isEmpty && (model.loading || !model.loaded) {
                SkeletonBlock(height: Size.row * 8).padding(Space.margin).padding(.top, Size.row)
            } else if model.posts.isEmpty {
                VStack {
                    Spacer()
                    if model.failed || model.offline {
                        ErrorState(Text("Couldn't load the feed.", bundle: .module)) { Task { await model.refresh() } }
                    } else if model.followingOnly {
                        EmptyState("Nobody you follow has posted yet.", actionTitle: "See For you", bundle: .module, action: switchToForYou)
                    } else {
                        EmptyState("No posts near you yet. Post the first one.", actionTitle: "Post", bundle: .module, action: post)
                    }
                    Spacer()
                }
            } else {
                pages
            }
        }
        .connectionBanner(model.offline ? .offline : nil)
        .toast($model.toast)
        .sheet(item: $commentsFor) { p in
            Comments(env: model.env, registry: registry, post: p) { model.adjustComments(of: p.id, by: $0) }
        }
        // Players are keyed by row index: anything that removes a row must drop them.
        .postMenu(model: model, post: $overflow) { pool.reset() }
    }

    /// Pages run under the status bar and the tab bar; each pads its content clear of the tab bar.
    private var pages: some View {
        GeometryReader { geo in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.posts.enumerated()), id: \.element.id) { i, p in
                        Group {
                            if let path = p.videoPath {
                                let url = model.env.media.publicURL(bucket: .posts, path: path)
                                VideoPage(model: model, post: p, player: pool.player(for: i, url: url),
                                          pool: pool, comments: { commentsFor = p }, overflow: { overflow = p },
                                          retry: { pool.retry(i, url: url) })
                            } else {
                                PhotoPage(model: model, post: p, comments: { commentsFor = p }, overflow: { overflow = p })
                            }
                        }
                        .padding(.bottom, geo.safeAreaInsets.bottom)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(i)
                        .onAppear { if i >= model.posts.count - 3 { Task { await model.more() } } }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .ignoresSafeArea()
            .onChange(of: current) { pool.play(current ?? 0) }
            // A refresh replaces the posts under the players, or index 0 plays a stale video.
            .onChange(of: model.posts.first?.id) { pool.reset() }
            .onAppear { pool.play(current ?? 0) }
            .onDisappear { pool.pauseAll() }
        }
    }
}
