import Core
import Foundation
import Testing
@testable import Backend

/// LivePosts, LiveShowdown, LiveMarket, LiveProgress. Writers: jaylen (05) and bree (11).
@Suite(.serialized, .enabled(if: Live.available)) struct LiveFeedMarketTests {
    private func posts(_ u: Live.Seed) async throws -> LivePosts { LivePosts(ctx: try await Live.ctx(u)) }
    private func market(_ u: Live.Seed) async throws -> LiveMarket { LiveMarket(ctx: try await Live.ctx(u)) }
    private func garage(_ u: Live.Seed) async throws -> LiveGarage { LiveGarage(ctx: try await Live.ctx(u), changes: FanoutTable()) }

    private func newPost(_ p: LivePosts, photos: [String] = []) async throws -> Post {
        try await p.createPost(NewPost(videoPath: photos.isEmpty ? "\(Live.Seed.jaylen.id.key)/v.mp4" : nil, photoPaths: photos,
                                       posterPath: "\(Live.Seed.jaylen.id.key)/p.jpg", caption: Live.unique("cap"),
                                       durationMs: photos.isEmpty ? 5000 : 0))
    }

    @Test func feedsPageAndMarkLikes() async throws {
        let p = try await posts(.marcus)
        let first = try await p.forYou(after: nil, limit: 1)
        #expect(first.items.count == 1)
        let next = try #require(first.next)
        #expect(next.raw == "1")
        let second = try await p.forYou(after: next, limit: 100)
        #expect(second.next == nil)
        #expect(!second.items.contains { $0.id == first.items[0].id })
        let following = try await p.followingFeed(after: nil, limit: 500)
        #expect(following.items.count <= 50)
        let tiny = try await p.followingFeed(after: nil, limit: 1)
        if let cursor = tiny.next {
            let rest = try await p.followingFeed(after: cursor, limit: 50)
            #expect(!rest.items.contains { $0.id == tiny.items[0].id })
        }
    }

    @Test func postLifecycleLikesCommentsHide() async throws {
        let p = try await posts(.jaylen), other = try await posts(.bree)
        let post = try await newPost(p)
        #expect(post.authorID == Live.Seed.jaylen.id && !post.likedByMe)
        #expect(try await p.posts(by: Live.Seed.jaylen.id).contains { $0.id == post.id })

        let caption = Live.unique("new")
        #expect(try await p.updateCaption(post.id, caption: caption).caption == caption)
        // Not the author: the update matches no row and the caption stays.
        _ = try await other.updateCaption(post.id, caption: "hijack")
        #expect(try await p.post(post.id).caption == caption)

        try await other.like(post.id)
        try await other.like(post.id)  // ignored duplicate
        #expect(try await other.post(post.id).likedByMe)
        #expect(try await !p.post(post.id).likedByMe)
        try await other.unlike(post.id)
        #expect(try await !other.post(post.id).likedByMe)

        let c = try await other.addComment("nice", to: post.id)
        #expect(try await p.comments(on: post.id).map(\.id) == [c.id])
        try await other.deleteComment(c.id)
        #expect(try await p.comments(on: post.id).isEmpty)

        try await other.hidePost(post.id)
        try await other.hidePost(post.id)
        try await p.deletePost(post.id)
        await #expect(throws: WaypointsError.notFound) { try await p.post(post.id) }
    }

    @Test func photoPostKeepsAtMostTheCap() async throws {
        let p = try await posts(.jaylen)
        let paths = (0..<(Post.maxPhotos + 2)).map { "\(Live.Seed.jaylen.id.key)/\($0).jpg" }
        let post = try await newPost(p, photos: paths)
        #expect(post.photoPaths == Array(paths.prefix(Post.maxPhotos)))
        try await p.deletePost(post.id)
    }

    @Test func postsFromAMeetAndInvalidPost() async throws {
        let p = try await posts(.marcus)
        _ = try await p.postsFromMeet(MeetID(raw: UUID(uuidString: "d0000000-0000-4000-8000-000000000001")!))
        let err = await Live.error {
            try await p.createPost(NewPost(videoPath: "x.mp4", posterPath: "p.jpg", caption: String(repeating: "x", count: 151),
                                           durationMs: 1000))
        }
        guard case .invalid = err else { Issue.record("expected invalid, got \(String(describing: err))"); return }
    }

    @Test func followUnfollow() async throws {
        let p = try await posts(.jaylen)
        let before = try await p.followingCount()
        try await p.unfollow(Live.Seed.nick.id)
        try await p.follow(Live.Seed.nick.id)
        try await p.follow(Live.Seed.nick.id)
        #expect(try await p.isFollowing(Live.Seed.nick.id))
        #expect(try await p.followingCount() >= 1)
        try await p.unfollow(Live.Seed.nick.id)
        #expect(try await !p.isFollowing(Live.Seed.nick.id))
        #expect(try await p.followingCount() <= before)
    }

    @Test func showdownEnterVoteRankWithdraw() async throws {
        let g = try await garage(.jaylen)
        let s = LiveShowdown(ctx: try await Live.ctx(.jaylen))
        let car = try await g.createCar(NewCar(year: 1999, make: "Testmake", model: Live.unique("SD")))
        #expect(try await s.entry(for: car.id) == nil)
        // Entering needs a photo (`car_has_photo`).
        await #expect(throws: WaypointsError.forbidden) { try await s.enter(car.id, class: .classic) }
        _ = try await g.addPhoto(to: car.id, media: StoredMedia(bucket: .cars, path: "\(Live.Seed.jaylen.id.key)/sd.jpg", width: 4, height: 3))
        let entry = try await s.enter(car.id, class: .classic)
        #expect(entry.carID == car.id && entry.showdownClass == .classic)
        #expect(try await s.entry(for: car.id)?.carID == car.id)
        let all = try await s.rankings(in: .classic, period: .allTime, limit: 0)  // clamped to 1
        #expect(all.count == 1)
        let ranked = try await s.rankings(in: .classic, period: .allTime, limit: 500)
        #expect(ranked.contains { $0.car.id == car.id && $0.owner.userID == Live.Seed.jaylen.id })
        _ = try await s.rankings(in: .street, period: .week, limit: 10)

        // bree judges a pair if the server offers one; the vote may not involve our car.
        let judge = LiveShowdown(ctx: try await Live.ctx(.bree))
        if let pair = try await judge.nextPair(in: .street) {
            #expect(pair.left.car.id != pair.right.car.id)
            try await judge.vote(winner: pair.left.car.id, loser: pair.right.car.id)
        }
        try await s.withdraw(car.id)
        #expect(try await s.entry(for: car.id) == nil)
        try await g.deleteCar(car.id)
    }

    @Test func marketListingLifecycle() async throws {
        let m = try await market(.bree), buyer = try await market(.jaylen)
        let near = Coordinate(latitude: 39.95, longitude: -75.16)
        let draft = ListingDraft(kind: .part, title: Live.unique("Wheels"), priceCents: 50_000, condition: .used,
                                 description: "test", fits: Fitment(make: "Testmake", model: "T", yearFrom: 1990, yearTo: 2000),
                                 region: "Philly", photoPaths: ["\(Live.Seed.bree.id.key)/l.jpg"], category: .wheelsTires,
                                 near: near)
        let listing = try await m.createListing(draft)
        #expect(listing.sellerID == Live.Seed.bree.id && listing.photos.count == 1 && !listing.savedByMe)

        let filter = ListingFilter(kind: .part, query: draft.title, fits: Fitment(make: "Testmake", model: "T", yearFrom: 1995, yearTo: 1998),
                                   near: near, category: .wheelsTires, radiusMeters: 5000, minPriceCents: 10_000,
                                   maxPriceCents: 60_000, conditions: [.used, .new])
        #expect(try await buyer.listings(filter, after: nil, limit: 10).items.map(\.id) == [listing.id])
        var miss = filter
        miss.maxPriceCents = 100
        #expect(try await buyer.listings(miss, after: nil, limit: 10).items.isEmpty)
        let page = try await buyer.listings(ListingFilter(), after: nil, limit: 1)
        if let cursor = page.next {
            #expect(!(try await buyer.listings(ListingFilter(), after: cursor, limit: 1).items.contains { $0.id == page.items[0].id }))
        }

        try await buyer.save(listing.id)
        try await buyer.save(listing.id)
        #expect(try await buyer.listing(listing.id).savedByMe)
        #expect(try await buyer.savedListings().contains { $0.id == listing.id })
        try await buyer.unsave(listing.id)
        #expect(try await !buyer.savedListings().contains { $0.id == listing.id })

        var edited = listing
        edited.priceCents = 45_000
        #expect(try await m.updateListing(edited).priceCents == 45_000)
        #expect(try await m.listings(by: Live.Seed.bree.id).contains { $0.id == listing.id })
        try await m.setStatus(.pending, for: listing.id)
        #expect(try await m.listing(listing.id).status == .pending)
        try await m.relist(listing.id)
        #expect(try await m.listing(listing.id).status == .active)
        try await m.setStatus(.sold, for: listing.id)
        // A sold listing cannot be relisted; another seller's never can.
        await #expect(throws: WaypointsError.notFound) { try await m.relist(listing.id) }
        await #expect(throws: WaypointsError.notFound) { try await buyer.relist(listing.id) }
        try await m.setStatus(.removed, for: listing.id)
        #expect(try await !m.listings(by: Live.Seed.bree.id).contains { $0.id == listing.id })
        try await m.ctxDelete(listing.id)
    }

    @Test func activeListingForACar() async throws {
        let g = try await garage(.bree), m = try await market(.bree)
        let car = try await g.createCar(NewCar(year: 2005, make: "Testmake", model: Live.unique("L")))
        #expect(try await m.activeListing(forCar: car.id) == nil)
        let listing = try await m.createListing(ListingDraft(kind: .car, title: Live.unique("Car"), priceCents: 1_000_000,
                                                             condition: .used, description: "", carID: car.id, region: "NJ"))
        #expect(try await m.activeListing(forCar: car.id)?.id == listing.id)
        try await m.ctxDelete(listing.id)
        try await g.deleteCar(car.id)
    }

    @Test func progressRaceResultsAndCarOfWeek() async throws {
        let ctx = try await Live.ctx(.jaylen)
        let progress = LiveProgress(ctx: ctx)
        let g = try await garage(.jaylen)
        let car = try await g.createCar(NewCar(year: 2003, make: "Testmake", model: Live.unique("R")))
        let saved = try await progress.saveRaceResult(RaceResult(userID: Live.Seed.jaylen.id, carID: car.id, mods: ["intake"],
                                                                 reactionMs: 450, etMs: 11_900, trapMphX10: 1150, sixtyFtMs: 1800,
                                                                 inputLog: Data([1, 2, 3])))
        #expect(saved.etMs == 11_900 && saved.inputLog == Data([1, 2, 3]))
        #expect(try await progress.raceResults(for: car.id).map(\.id) == [saved.id])
        #expect(try await progress.raceResults(by: Live.Seed.jaylen.id, limit: 50).contains { $0.id == saved.id })
        #expect(try await progress.bestRaceResults(limit: 1).first.map { $0.etMs <= 11_900 } == true)

        let mine = try await progress.myProgress()
        #expect(Set(mine.map(\.key)) == Set(LiveProgress.targets.keys))
        #expect(mine.allSatisfy { $0.current <= $0.target })
        #expect(mine.first { $0.key == "strip_12s" }?.current == 1)
        _ = try await progress.achievements(of: Live.Seed.marcus.id)

        let pick = try await progress.carOfWeek()
        #expect(pick.variantID > 0 && !pick.label.isEmpty)
        try await progress.saveCarOfWeekRun(etMs: 12_500, trapMphX10: 1100, reactionMs: 500, modelVersion: 1)
        #expect(try await progress.carOfWeekRuns().contains { $0.userID == Live.Seed.jaylen.id })
        try await g.deleteCar(car.id)  // cascades the race result
    }

    @Test func signedOutThrows() async {
        let ctx = Live.context()
        await #expect(throws: WaypointsError.notSignedIn) { try await LivePosts(ctx: ctx).like(PostID()) }
        await #expect(throws: WaypointsError.notSignedIn) { try await LiveMarket(ctx: ctx).save(ListingID()) }
        await #expect(throws: WaypointsError.notSignedIn) { try await LiveProgress(ctx: ctx).myProgress() }
    }
}

extension LiveMarket {
    /// Test cleanup: sellers may delete their own listings.
    func ctxDelete(_ id: ListingID) async throws {
        try await ctx.run { _ = try await ctx.table("listings").delete(returning: .minimal).eq("id", value: id.key).execute() }
    }
}
