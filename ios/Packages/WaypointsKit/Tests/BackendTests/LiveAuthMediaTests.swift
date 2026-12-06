import Core
import Foundation
import ImageIO
import Supabase
import Synchronization
import Testing
@testable import Backend

/// LiveAuth, LiveMedia, LiveActivity, LiveGuides and the `Backend` composition root.
/// Serialized: the device-token tests share `DeviceTokenStore` (UserDefaults).
@Suite(.serialized, .enabled(if: Live.available)) struct LiveAuthMediaTests {
    /// Uploads carry a year-long Cache-Control; a shared session would answer from its cache.
    static let uncached: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        return URLSession(configuration: c)
    }()
    @Test func deviceTokensRegisterTwiceAndRemove() async throws {
        let p = LiveProfiles(ctx: try await Live.ctx(.ray), changes: Fanout())
        let token = String(repeating: "ab", count: 32) + String(UUID().uuidString.prefix(4))
        try await p.registerDeviceToken(token, environment: .sandbox)
        try await p.registerDeviceToken(token, environment: .sandbox)  // ignored duplicate
        #expect(DeviceTokenStore.last == token)
        try await p.removeDeviceToken(token)
        DeviceTokenStore.clear()
        #expect(DeviceTokenStore.last == nil)
    }

    @Test func compositionRoot() async {
        let live = Backend.makeLive(config: Live.config)
        #expect(live.auth is LiveAuth && live.profiles is LiveProfiles && live.guides is LiveGuides && live.media is LiveMedia)
        var keyless = Live.config
        keyless = AppConfig(supabaseURL: keyless.supabaseURL, supabaseAnonKey: "", gatewayURL: keyless.gatewayURL, appVersion: "t")
        #expect(Backend.makeLive(config: keyless).auth is PreviewStore)
        #expect(Backend.makePreview().activity is PreviewActivity)
        await #expect(throws: WaypointsError.invalid("auth is not the live service")) {
            try await Backend.debugSignIn(PreviewStore(), email: "a@b.c", password: "x")
        }
    }

    @Test func signedOutStartAndBadCredentials() async throws {
        let auth = LiveAuth(ctx: Live.context())
        #expect(await auth.currentSession() == nil)
        let stream = await auth.sessions()
        #expect(await first(stream) == .some(nil))
        await #expect(throws: WaypointsError.notSignedIn) { try await auth.accessToken() }
        await #expect(throws: WaypointsError.notSignedIn) { try await auth.completeOnboarding() }
        await #expect(throws: WaypointsError.notSignedIn) { try await auth.deleteAccount() }
        await #expect(throws: WaypointsError.invalid("email")) { try await auth.sendEmailCode(to: "  not-an-address ") }
        #expect(await Live.error { try await auth.verifyEmailCode("12-34-56", email: "\(Live.unique("nobody"))@waypoints.test") } != nil)
        #expect(await Live.error { try await auth.signInWithApple(idToken: "garbage", nonce: "n") } != nil)
        #expect(await Live.error { try await auth.debugSignIn(email: Live.Seed.marcus.email, password: "wrong") } != nil)
        try await auth.signOut()  // signing out while signed out is harmless
        #expect(await auth.currentSession() == nil)
    }

    @Test func suspendedAccountIsRefused() async {
        let auth = LiveAuth(ctx: Live.context())
        await #expect(throws: WaypointsError.suspended) {
            try await Backend.debugSignIn(auth, email: Live.Seed.deals.email, password: Live.password)
        }
        #expect(await auth.currentSession() == nil)
    }

    @Test func seedSignInSignOutPublishes() async throws {
        let ctx = Live.context()
        let auth = LiveAuth(ctx: ctx)
        let stream = await auth.sessions()
        #expect(await first(stream) == .some(nil))
        let session = try await auth.debugSignIn(email: Live.Seed.alexis.email, password: Live.password)
        #expect(session.userID == Live.Seed.alexis.id && !session.needsOnboarding)
        #expect(await first(stream)??.userID == Live.Seed.alexis.id)
        #expect(await auth.currentSession()?.userID == Live.Seed.alexis.id)
        #expect(try await !auth.accessToken().isEmpty)
        // A registered token is removed on sign-out (NTF-5).
        let token = "feed" + String(UUID().uuidString.prefix(8))
        try await LiveProfiles(ctx: ctx, changes: Fanout()).registerDeviceToken(token, environment: .sandbox)
        try await auth.signOut()
        #expect(DeviceTokenStore.last == nil)
        #expect(await auth.currentSession() == nil)
    }

    /// A fresh account: sign up, onboard, upload, read activity, delete. Cleans up after itself.
    @Test func freshAccountLifecycleEndsInDeletion() async throws {
        let email = "\(Live.unique("t"))@waypoints.test"
        let signup = Live.context()
        _ = try await signup.client.auth.signUp(email: email, password: Live.password)

        let ctx = Live.context()
        let auth = LiveAuth(ctx: ctx)
        let session = try await auth.debugSignIn(email: email, password: Live.password)
        #expect(session.needsOnboarding)
        try await LiveProfiles(ctx: ctx, changes: Fanout()).acceptTerms()
        try await auth.completeOnboarding()
        #expect(await auth.currentSession()?.needsOnboarding == false)

        let media = LiveMedia(ctx: ctx)
        let progress = ProgressLog()
        let stored = try await media.upload(tinyPNG, contentType: "image/png", to: .avatars) { progress.add($0) }
        #expect(stored.path.hasPrefix(session.userID.key + "/") && stored.path.hasSuffix(".jpeg"))
        #expect(stored.width == 1 && stored.height == 1)
        #expect(progress.values.first == 0 && progress.values.last == 1)
        let (data, response) = try await Self.uncached.data(from: media.publicURL(bucket: .avatars, path: stored.path))
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && !data.isEmpty)

        let dm = try await media.upload(tinyPNG, contentType: "image/png", to: .messages) { _ in }
        // A type the bucket refuses (`allowed_mime_types`) surfaces as a server error.
        let refused = await Live.error { try await media.upload(Data("hi".utf8), contentType: "text/plain", to: .messages) { _ in } }
        guard case .server = refused else { Issue.record("expected server, got \(String(describing: refused))"); return }
        let signed = try await media.signedURL(bucket: .messages, path: dm.path)
        #expect((try await URLSession.shared.data(from: signed).1 as? HTTPURLResponse)?.statusCode == 200)
        try await media.delete(dm)
        await #expect(throws: WaypointsError.self) { try await media.signedURL(bucket: .messages, path: dm.path) }

        let activity = LiveActivity(ctx: ctx, unread: Fanout())
        #expect(try await activity.recent(limit: 10).isEmpty)
        try await activity.markAllRead()
        #expect(await first(await activity.unreadCount()) == 0)

        // Deletion removes the uploaded avatar too.
        try await auth.deleteAccount()
        #expect(await auth.currentSession() == nil)
        let gone = try await Self.uncached.data(from: media.publicURL(bucket: .avatars, path: stored.path)).1
        #expect((gone as? HTTPURLResponse)?.statusCode != 200)
        #expect(await Live.error { try await LiveAuth(ctx: Live.context()).debugSignIn(email: email, password: Live.password) } != nil)
    }

    @Test func mediaRefusals() async throws {
        let media = LiveMedia(ctx: try await Live.ctx(.alexis))
        await #expect(throws: WaypointsError.forbidden) { try await media.upload(tinyPNG, contentType: "image/png", to: .catalog) { _ in } }
        await #expect(throws: WaypointsError.invalid("image")) {
            try await media.upload(Data("not an image".utf8), contentType: "image/jpeg", to: .cars) { _ in }
        }
        let big = Data(count: LiveMedia.maxBytes + 1)
        await #expect(throws: WaypointsError.invalid("size")) { try await media.upload(big, contentType: "video/mp4", to: .posts) { _ in } }
        let signedOut = LiveMedia(ctx: Live.context())
        await #expect(throws: WaypointsError.notSignedIn) { try await signedOut.upload(tinyPNG, contentType: "image/png", to: .cars) { _ in } }
        #expect(media.publicURL(bucket: .cars, path: "a/b.jpg").absoluteString.hasSuffix("/storage/v1/object/public/cars/a/b.jpg"))
    }

    @Test func downscaleCapsTheLongEdge() throws {
        let size = 3000
        let ctx = CGContext(data: nil, width: size, height: size / 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let image = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        let scaled = try #require(LiveMedia.downscaledJPEG(out as Data))
        #expect(scaled.width == LiveMedia.maxPixels && scaled.height == LiveMedia.maxPixels / 2)
        #expect(LiveMedia.downscaledJPEG(Data()) == nil)
    }

    @Test func activityReadsAndUnread() async throws {
        let activity = LiveActivity(ctx: try await Live.ctx(.marcus), unread: Fanout())
        let items = try await activity.recent(limit: 5)
        #expect(items.count <= 5)
        #expect(items.map(\.createdAt) == items.map(\.createdAt).sorted(by: >))
        #expect(await first(await activity.unreadCount()) != nil)
        let signedOut = LiveActivity(ctx: Live.context(), unread: Fanout())
        await #expect(throws: WaypointsError.notSignedIn) { try await signedOut.recent(limit: 1) }
        await #expect(throws: WaypointsError.notSignedIn) { try await signedOut.markAllRead() }
    }

    @Test func guidesReadSearchVote() async throws {
        let guides = LiveGuides(ctx: try await Live.ctx(.alexis))
        let honda = try await guides.guidesForMake("Honda")
        #expect(!honda.isEmpty && honda.allSatisfy { $0.make == "Honda" })
        #expect(honda.map(\.task) == honda.map(\.task).sorted())
        let s2000 = try await guides.guides(forModel: "Honda", model: "S2000")
        #expect(!s2000.isEmpty && s2000.allSatisfy { $0.model == "S2000" })
        #expect(try await guides.search("oil").contains { $0.task.localizedCaseInsensitiveContains("oil") })
        #expect(try await guides.guidesForMake("NoSuchMake").isEmpty)
        let g = s2000[0]
        try await guides.unvote(g.id)
        try await guides.vote(g.id)
        try await guides.vote(g.id)
        #expect(try await guides.guide(g.id).votedByMe)
        try await guides.unvote(g.id)
        #expect(try await !guides.guide(g.id).votedByMe)
        await #expect(throws: WaypointsError.notFound) { try await guides.guide(GuideID()) }
    }
}

/// Collects upload progress values from the `@Sendable` callback.
final class ProgressLog: Sendable {
    private let log = Mutex<[Double]>([])
    func add(_ v: Double) { log.withLock { $0.append(v) } }
    var values: [Double] { log.withLock { $0 } }
}
