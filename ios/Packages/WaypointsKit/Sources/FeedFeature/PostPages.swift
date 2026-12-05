import AVFoundation
import Combine
import Core
import DesignSystem
import SwiftUI

struct VideoPage: View {
    let model: FeedModel
    let post: Post
    let player: AVPlayer
    let pool: PlayerPool
    let comments: () -> Void
    let overflow: () -> Void
    let retry: () -> Void
    @State private var paused = false
    @State private var heart: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// FEED-8: the item failed to load or to play; the poster stays with "Try again".
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .bottom) {
            // Full-bleed: MediaView needs the frame's own ratio.
            GeometryReader { g in
                MediaView(url: model.env.media.publicURL(bucket: .posts, path: post.posterPath), aspectRatio: g.size.width / max(g.size.height, 1),
                          cornerRadius: 0, label: Text(verbatim: post.caption))
            }
            if failed {
                VStack(spacing: Space.s12) {
                    Text("Couldn't play this.", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
                    SecondaryButton("Try again", bundle: .module) { failed = false; retry() }
                }
                .padding(Space.s16)
                .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r12))
                .padding(.horizontal, Space.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onLongPressGesture { overflow() }
                .accessibilityAction(named: Text("More options", bundle: .module)) { overflow() }
            } else {
                PlayerLayerView(player: player)
                    .onTapGesture(count: 2) { loc in
                        if !post.likedByMe { model.toggleLike(post) }
                        heart = loc
                        Task { try? await Task.sleep(for: .seconds(Timing.likeHeart)); heart = nil }
                    }
                    .onTapGesture {
                        paused = player.rate != 0
                        if paused { player.pause() } else { player.play() }
                        pool.muted = false
                    }
                    .onLongPressGesture { overflow() }
                    .accessibilityElement()
                    .accessibilityLabel(post.caption.isEmpty ? Text("Video", bundle: .module) : Text(verbatim: post.caption))
                    .accessibilityValue(paused ? Text("Paused", bundle: .module) : Text("Playing", bundle: .module))
                    .accessibilityAddTraits([.isButton, .startsMediaSession])
                    .accessibilityAction {
                        paused = player.rate != 0
                        if paused { player.pause() } else { player.play() }
                        pool.muted = false
                    }
                    .accessibilityAction(named: Text(post.likedByMe ? "Unlike" : "Like", bundle: .module)) { model.toggleLike(post) }
                    .accessibilityAction(named: Text("More options", bundle: .module)) { overflow() }
            }
            if let heart {
                Image(systemName: "heart.fill").font(.system(size: Size.likeHeart)).foregroundStyle(Color.brake)
                    .position(heart).transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            }
            PostOverlay(model: model, post: post, comments: comments)
        }
        .clipped()
        .motion(.quick, value: heart)
        .haptic(.tap, trigger: post.likedByMe)
        .onReceive(player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)) { failed = $0 == .failed }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)) {
            if ($0.object as? AVPlayerItem) === player.currentItem { failed = true }
        }
    }

}

/// Author, caption, tags, and the like/comment/share rail over a video or photo post (FEED-3, FEED-4).
struct PostOverlay: View {
    let model: FeedModel
    let post: Post
    let comments: () -> Void
    @State private var expanded = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Gradients.scrim.allowsHitTesting(false)
            HStack(alignment: .bottom) {
                info
                Spacer()
                rail
            }
            .padding(Space.margin)
            .padding(.bottom, Space.s16)
        }
    }

    private var info: some View {
        let author = model.authors[post.authorID]
        return VStack(alignment: .leading, spacing: Space.s8) {
            HStack(spacing: Space.s8) {
                Button { model.env.router.open(.profile(post.authorID)) } label: {
                    HStack(spacing: Space.s8) {
                        Avatar(name: author?.displayName ?? "", url: author?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                        Text(verbatim: "@\(author?.handle ?? "")").typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
                    }
                }
                .buttonStyle(PressScaleStyle())
                if model.following[post.authorID] == false && post.authorID != model.me {
                    QuietButton("Follow", bundle: .module) { model.follow(post.authorID) }
                }
            }
            if !post.caption.isEmpty {
                Text(verbatim: post.caption).typeStyle(.body).foregroundStyle(Color.chalk).lineLimit(expanded ? nil : 2)
                    .onTapGesture { expanded.toggle() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(expanded ? Text("Shows less", bundle: .module) : Text("Shows the whole caption", bundle: .module))
            }
            if let id = post.carID, let car = model.cars[id] {
                Button { model.env.router.open(.car(id)) } label: {
                    CarBadge(car.shortLabel, icon: author?.markerIcon ?? "coupe", paint: car.colorHex.flatMap { Color(paintHex: $0) } ?? .dust)
                }
                .buttonStyle(PressScaleStyle())
            }
            if let id = post.meetID, let meet = model.meets[id] {
                Button { model.env.router.open(.meet(id)) } label: {
                    Text("At \(meet.title)", bundle: .module).typeStyle(.sub).foregroundStyle(Color.chalk)
                }
                .buttonStyle(PressScaleStyle())
            }
            if let id = post.roadID, let road = model.roads[id] {
                Button { model.env.router.open(.road(id)) } label: {
                    Text("On \(road.name)", bundle: .module).typeStyle(.sub).foregroundStyle(Color.chalk)
                }
                .buttonStyle(PressScaleStyle())
            }
        }
    }

    private var rail: some View {
        VStack(spacing: Space.s16) {
            railButton(post.likedByMe ? "heart.fill" : Symbol.like, count: post.likeCount, tint: post.likedByMe ? .brake : .chalk, label: "Like") {
                model.toggleLike(post)
            }
            railButton(Symbol.comment, count: post.commentCount, tint: .chalk, label: "Comments", action: comments)
            if let url = Route.post(post.id).shareURL {
                ShareLink(item: url) {
                    Image.symbol(Symbol.share).font(.title2).foregroundStyle(Color.chalk).frame(width: Size.hitTarget, height: Size.hitTarget)
                }
                .accessibilityLabel(Text("Share", bundle: .module))
            }
        }
    }

    private func railButton(_ symbol: String, count: Int, tint: Color, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: Space.s2) {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint)
                Text(readout: count.formatted(.number), token: .readoutS).foregroundStyle(Color.chalk)
            }
            .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Text(label, bundle: .module))
        .accessibilityValue(Text(verbatim: count.formatted(.number)))
    }
}

// MARK: FEED-11 photo posts

/// A photo post: up to 6 photos swiped sideways inside the vertical pager, with the same overlay.
struct PhotoPage: View {
    let model: FeedModel
    let post: Post
    let comments: () -> Void
    let overflow: () -> Void
    @State private var page = 0
    @State private var heart: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $page) {
                ForEach(Array(post.photoPaths.enumerated()), id: \.offset) { i, path in
                    GeometryReader { g in
                        MediaView(url: model.env.media.publicURL(bucket: .posts, path: path), aspectRatio: g.size.width / max(g.size.height, 1),
                                  cornerRadius: 0, label: Text(verbatim: post.caption))
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: post.photoPaths.count > 1 ? .always : .never))
            .onTapGesture(count: 2) { loc in
                if !post.likedByMe { model.toggleLike(post) }
                heart = loc
                Task { try? await Task.sleep(for: .seconds(Timing.likeHeart)); heart = nil }
            }
            .onLongPressGesture { overflow() }
            .accessibilityAction(named: Text(post.likedByMe ? "Unlike" : "Like", bundle: .module)) { model.toggleLike(post) }
            .accessibilityAction(named: Text("More options", bundle: .module)) { overflow() }
            if let heart {
                Image(systemName: "heart.fill").font(.system(size: Size.likeHeart)).foregroundStyle(Color.brake)
                    .position(heart).transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            }
            PostOverlay(model: model, post: post, comments: comments)
        }
        .clipped()
        .motion(.quick, value: heart)
        .haptic(.tap, trigger: post.likedByMe)
    }
}
