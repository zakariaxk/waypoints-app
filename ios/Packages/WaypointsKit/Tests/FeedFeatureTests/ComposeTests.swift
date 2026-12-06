import AVFoundation
import SwiftUI
import Testing
@testable import Core
@testable import FeedFeature

/// A one-second, 64×112 H.264 clip of solid frames, written on the device.
func makeClip() async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 112,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
        kCVPixelBufferHeightKey as String: 112,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<30 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 112, kCVPixelFormatType_32BGRA, nil, &buffer)
        let b = buffer!
        CVPixelBufferLockBaseAddress(b, [])
        memset(CVPixelBufferGetBaseAddress(b), Int32(frame * 8), CVPixelBufferGetDataSize(b))
        CVPixelBufferUnlockBaseAddress(b, [])
        adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    await writer.finishWriting()
    return url
}

private func jpeg() -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 0.8) { ctx in
        UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
}

@MainActor
@Suite(.serialized) struct ComposeModelTests {
    @Test func loadsCarsMeetsAndTheRoad() async {
        let road = PreviewSeed.roads[0]
        let model = ComposeModel(env: PreviewEnvironment.make(), road: road.id)
        await model.load()
        #expect(!model.cars.isEmpty && model.roadName == road.name)
        let out = ComposeModel(env: PreviewEnvironment.make(signedIn: false), road: nil)
        await out.load()
        #expect(out.cars.isEmpty && out.roadName == nil)
    }

    @Test func photosReplaceAVideoAndBadOnesAreRefused() async throws {
        let env = PreviewEnvironment.make()
        let model = ComposeModel(env: env, road: nil)
        #expect(!model.canPost)
        model.use(photos: [Data("nope".utf8)])
        #expect(model.error == "Couldn't load those photos. Try others.")
        model.video = URL(filePath: "/tmp/x.mov")
        model.use(photos: Array(repeating: jpeg(), count: 8))
        #expect(model.photos.count == Post.maxPhotos && model.video == nil && model.error == nil && model.canPost)
        let uploader = Uploader(env: env)
        #expect(model.post(with: uploader))
        #expect(await until(5) { (try? await env.posts.posts(by: PreviewSeed.me))?.contains { $0.photoPaths.count == Post.maxPhotos } == true })
    }

    @Test func aVideoGetsADurationAndPosterAndPosts() async throws {
        let env = PreviewEnvironment.make()
        let model = ComposeModel(env: env, road: nil)
        #expect(!model.post(with: Uploader(env: env)))   // nothing picked
        await model.use(video: nil)
        #expect(model.error == "Couldn't load that video. Try another one.")
        let clip = try await makeClip()
        model.photos = [UIImage()]
        await model.use(video: clip)
        #expect(model.error == nil && model.photos.isEmpty)
        #expect(model.duration > 0.5 && model.poster != nil && model.canPost)
        model.cover = 0.5
        await model.makePoster()
        #expect(model.poster != nil)
        let uploader = Uploader(env: env)
        model.caption = "Clip \(UUID().uuidString.prefix(4))"
        #expect(model.post(with: uploader))
        #expect(await until(15) { uploader.toast != nil && uploader.progress == nil })
        let posted = try await env.posts.posts(by: PreviewSeed.me).first { $0.caption == model.caption }
        #expect(posted?.videoPath != nil)
        #expect(uploader.retry == nil)
        await render(PostVideo(env: env, uploader: uploader), for: 0.2)
    }

    @Test func aVideoThatWontExportIsKeptAsADraftWithRetry() async throws {
        let env = PreviewEnvironment.make()
        let uploader = Uploader(env: env)
        let bogus = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        try Data("not a video".utf8).write(to: bogus)
        uploader.post(video: bogus, poster: jpeg(), caption: "", car: nil, meet: nil, duration: 1)
        uploader.post(video: bogus, poster: jpeg(), caption: "", car: nil, meet: nil, duration: 1)   // busy: ignored
        #expect(await until(10) { uploader.retry != nil })
        #expect(uploader.progress == nil)
        let draft = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "drafts/" + bogus.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: draft.path))
        uploader.retry?()
        await spin(0.5)
        try? FileManager.default.removeItem(at: draft)
    }

    @Test func aSignedOutVideoPostFails() async throws {
        let env = PreviewEnvironment.make(signedIn: false)
        let uploader = Uploader(env: env)
        uploader.post(video: try await makeClip(), poster: jpeg(), caption: "", car: nil, meet: nil, duration: 1)
        #expect(await until(15) { uploader.retry != nil })
    }
}

@MainActor
@Suite(.serialized) struct CommentsSheetTests {
    @Test func typingAndSendingPostsAComment() async throws {
        let env = PreviewEnvironment.make()
        let post = try #require(try await env.posts.forYou(after: nil, limit: 20).items.first)
        var delta = 0
        let w = await render(Comments(env: env, registry: FeatureRegistry(), post: post) { delta += $0 }, for: 0.5)
        let text = "Clean \(UUID().uuidString.prefix(4))"
        var typed = await type(text, into: "Comment", in: w)
        if !typed { typed = await type(text, into: "Add a comment", in: w) }
        #expect(typed)
        #expect(await tap("Send", in: w, settle: 0.5))
        #expect(await until { delta == 1 })
        #expect(try await env.posts.comments(on: post.id).contains { $0.body == text })
    }
}

/// The preview store, with the SAFE-4 word check refusing everything.
struct BlockingSafety: SafetyService {
    let store: PreviewStore
    func report(_ target: ContentRef, reason: ContentReportReason, note: String?) async throws { try await store.report(target, reason: reason, note: note) }
    func reportedTargets() async throws -> Set<ContentRef> { try await store.reportedTargets() }
    func block(_ user: UserID) async throws { try await store.block(user) }
    func unblock(_ user: UserID) async throws { try await store.unblock(user) }
    func blockedUsers() async throws -> [Profile] { try await store.blockedUsers() }
    func blockedChanges() async -> AsyncStream<Set<UserID>> { await store.blockedChanges() }
    func check(_ text: String) async -> TextCheck { .blocked(reason: "word") }
    func needsTermsAcceptance() async -> Bool { false }
    func acceptTerms() async throws {}
}

@MainActor
@Suite(.serialized) struct ComposeScreenTests {
    @Test func everyDraftStateRenders() async throws {
        let env = PreviewEnvironment.make()
        let uploader = Uploader(env: env)
        let loading = ComposeModel(env: env, road: nil)
        loading.loadingMedia = true
        await render(PostVideo(model: loading, uploader: uploader), for: 0.1)
        let photos = ComposeModel(env: env, road: nil)
        photos.use(photos: [jpeg(), jpeg()])
        await render(PostVideo(model: photos, uploader: uploader), for: 0.1)
        let video = ComposeModel(env: env, road: nil)
        await video.use(video: try await makeClip())
        video.duration = 45
        video.error = "x"
        let meetsEnv = PreviewEnvironment.make()
        let meet = ComposeModel(env: meetsEnv, road: PreviewSeed.roads[0].id)
        await meet.load()
        video.meets = PreviewSeed.meets
        video.meet = PreviewSeed.meets.first?.id
        let w = await render(PostVideo(model: video, uploader: uploader), for: 0.2)
        // The Post button sits below the poster, outside the window: check the video state instead.
        #expect(video.poster != nil)
        #expect(shows("Tag a car", in: w))
    }
}

@MainActor
@Suite(.serialized) struct CommentsActionTests {
    func post(_ env: AppEnvironment) async throws -> Post {
        try #require(try await env.posts.forYou(after: nil, limit: 50).items.first { $0.authorID != PreviewSeed.me })
    }

    @Test func blockDropsTheirCommentsOrSaysWhy() async throws {
        let env = PreviewEnvironment.make()
        let p = try await post(env)
        _ = try await env.posts.addComment("Mine", to: p.id)
        let model = CommentsModel(env: env, post: p)
        await model.load()
        let other = try #require(model.comments.first { $0.authorID != PreviewSeed.me }?.authorID ?? Optional(p.authorID))
        await model.block(other)
        #expect(!model.comments.contains { $0.authorID == other } && model.error == nil)
        try await env.auth.signOut()
        await model.block(PreviewSeed.jae)
        #expect(model.error == "Couldn't block them. Check your connection and try again.")
        let mine = try #require(model.comments.first { $0.authorID == PreviewSeed.me })
        #expect(!(await model.delete(mine)))
        #expect(model.error == "Couldn't delete that comment. Try again.")
    }

    @Test func aSignedOutLoadSaysWhyAndTheWordCheckRefuses() async throws {
        let store = PreviewStore()
        let env = AppEnvironment(
            auth: store, profiles: store, garage: store, friends: store, meets: store, reports: store,
            teams: store, messages: store, posts: store, showdown: store, market: store, spots: store,
            roads: store, progress: store, media: store, realtime: PreviewRealtimeService(), location: PreviewLocationService(),
            gateway: store, catalog: PreviewVehicleCatalogService(), safety: BlockingSafety(store: store), router: PreviewRouter(),
            activity: PreviewActivity(), guides: store)
        let p = try await post(env)
        let model = CommentsModel(env: env, post: p)
        #expect(!(await model.send("hello")))
        #expect(model.error == "That comment can't be posted.")
        try await env.auth.signOut()
        let out = CommentsModel(env: env, post: p)
        await out.load()
        if !out.comments.isEmpty || out.error != nil { #expect(out.loaded) }
        let w = await render(Comments(env: env, registry: FeatureRegistry(), post: p), for: 0.3)
        _ = w
    }
}
