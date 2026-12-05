import Foundation
import Testing
@testable import Core

@Suite struct PreviewTeamTests {
    @Test func readsFollowTeamsRead() async throws {
        let s = await makeStore()
        #expect(try await s.myTeams().map(\.tag) == ["JLC", "SJS"])
        #expect(try await s.team(Seed.jlc).memberCount == 4)
        await #expect(throws: WaypointsError.notFound) { try await s.team(Seed.dvm) }   // private, not a member
        #expect(try await s.publicTeams(matching: nil).map(\.tag) == ["JLC", "SJS"])
        #expect(try await s.publicTeams(matching: "subies").map(\.tag) == ["SJS"])
        #expect(try await s.members(of: Seed.dvm).isEmpty)
        #expect(try await s.roles(of: Seed.dvm).isEmpty)
        #expect(try await s.channels(of: Seed.dvm).isEmpty)
        await #expect(throws: WaypointsError.notFound) { try await s.channel(S.dvmGeneral) }
        #expect(try await s.roles(of: Seed.jlc).map(\.name) == ["Owner", "Member"])   // rank 100 first, like LiveTeams
        #expect(try await s.channels(of: Seed.jlc).map(\.name) == ["general", "meets", "for-sale", "Garage"])
        try await s.block(Seed.rosa)
        await #expect(throws: WaypointsError.notFound) { try await s.team(Seed.sjs) }
        #expect(try await s.publicTeams(matching: nil).map(\.tag) == ["JLC"])
    }

    @Test func seededRolesMatchTheDatabase() async throws {
        let s = await makeStore()
        #expect(try await s.myPermissions(in: Seed.jlc) == [])
        await s.signIn(as: Seed.jae)
        #expect(try await s.myPermissions(in: Seed.jlc) == .all)
        let members = try await s.members(of: Seed.jlc)
        let roles = Dictionary(uniqueKeysWithValues: try await s.roles(of: Seed.jlc).map { ($0.id, $0) })
        #expect(members.allSatisfy { $0.roleID != nil })
        #expect(members.first { $0.userID == Seed.jae }.flatMap { roles[$0.roleID!] }?.rank == 100)
        #expect(members.first { $0.userID == Seed.me }.flatMap { roles[$0.roleID!] }?.permissions == [])
    }

    @Test func createTeamBootstrapsAndChecks() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.conflict("tag")) { try await s.createTeam(TeamDraft(name: "Copy", tag: "JLC")) }
        for bad in ["J", "TOOLONG", "abc", "AB1", "ÄBC"] {
            await #expect(throws: WaypointsError.invalid("tag")) { try await s.createTeam(TeamDraft(name: "X", tag: bad)) }
        }
        await #expect(throws: WaypointsError.invalid("name")) { try await s.createTeam(TeamDraft(name: "", tag: "NEW")) }
        await #expect(throws: WaypointsError.invalid("about")) {
            try await s.createTeam(TeamDraft(name: "X", tag: "NEW", about: String(repeating: "a", count: 301)))
        }
        let team = try await s.createTeam(TeamDraft(name: "Cherry Hill Night Crew", tag: "CHNC", isPublic: false))
        #expect(team.ownerID == Seed.me && team.memberCount == 1 && team.inviteCode?.count == 6)
        let roles = try await s.roles(of: team.id)
        #expect(roles.map(\.name) == ["Owner", "Member"] && roles.map(\.rank) == [100, 0])
        #expect(try await s.channels(of: team.id).map(\.kind) == [.text, .voice])
        #expect(try await s.myPermissions(in: team.id) == .all)
        _ = try await s.createTeam(TeamDraft(name: "Two", tag: "TWO"))
        _ = try await s.createTeam(TeamDraft(name: "Three", tag: "THREE"))
        await #expect(throws: WaypointsError.rateLimited) { try await s.createTeam(TeamDraft(name: "Four", tag: "FOUR")) }
    }

    @Test func joiningAndLeaving() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.notFound) { try await s.join(code: "dvm396") }   // the code is exact
        let dvm = try await s.join(code: "  DVM396 ")
        #expect(dvm.id == Seed.dvm && dvm.memberCount == 3)
        _ = try await s.join(code: "DVM396")   // already a member: no duplicate
        #expect(try await s.members(of: Seed.dvm).count == 3)
        #expect(try await s.members(of: Seed.dvm).first { $0.userID == Seed.me }?.roleID == Seed.memberRole(2))
        await #expect(throws: WaypointsError.forbidden) { try await s.joinPublic(Seed.dvm) }   // private
        await #expect(throws: WaypointsError.notFound) { try await s.joinPublic(TeamID()) }
        await #expect(throws: WaypointsError.conflict("member")) { try await s.joinPublic(Seed.jlc) }
        try await s.leave(Seed.dvm)
        await #expect(throws: WaypointsError.notFound) { try await s.leave(Seed.dvm) }
        await s.signIn(as: Seed.theo)
        await #expect(throws: WaypointsError.forbidden) { try await s.leave(Seed.dvm) }   // the owner cannot leave
        await s.signIn(as: Seed.chris)
        try await s.joinPublic(Seed.jlc)
        #expect(try await s.myPermissions(in: Seed.jlc) == [])
    }

    @Test func rolesNeverExceedTheEditor() async throws {
        let s = await makeStore()
        await s.signIn(as: Seed.jae)
        let mod = TeamRole(teamID: Seed.jlc, name: "Mod", rank: 10, permissions: [.manageRoles, .kick])
        _ = try await s.saveRole(mod)
        try await s.assign(mod.id, to: Seed.me, in: Seed.jlc)
        await s.signIn(as: Seed.me)
        #expect(try await s.myPermissions(in: Seed.jlc) == [.manageRoles, .kick])
        let admin = TeamRole(teamID: Seed.jlc, name: "Admin", rank: 20, permissions: [.manageTeam])
        await #expect(throws: WaypointsError.forbidden) { try await s.saveRole(admin) }
        let ownerRole = try await s.roles(of: Seed.jlc).first { $0.rank == 100 }!.id
        await #expect(throws: WaypointsError.forbidden) { try await s.assign(ownerRole, to: Seed.devon, in: Seed.jlc) }
        await #expect(throws: WaypointsError.invalid("role")) { try await s.assign(Seed.ownerRole(1), to: Seed.devon, in: Seed.jlc) }
        await #expect(throws: WaypointsError.notFound) { try await s.assign(mod.id, to: Seed.theo, in: Seed.jlc) }
        await #expect(throws: WaypointsError.invalid("name")) { try await s.saveRole(TeamRole(teamID: Seed.jlc, name: "", rank: 1, permissions: [])) }
        // Kick: anyone but the owner.
        try await s.kick(Seed.lena, from: Seed.jlc)
        await #expect(throws: WaypointsError.forbidden) { try await s.kick(Seed.jae, from: Seed.jlc) }
        await #expect(throws: WaypointsError.forbidden) { try await s.updateTeam(try await s.team(Seed.jlc)) }
        // Deleting a role clears it from members.
        try await s.deleteRole(mod.id)
        #expect(try await s.myPermissions(in: Seed.jlc) == [])
        await #expect(throws: WaypointsError.notFound) { try await s.deleteRole(mod.id) }
        await #expect(throws: WaypointsError.forbidden) { try await s.kick(Seed.devon, from: Seed.jlc) }
    }

    @Test func updateTeamKeepsOwnerAndChecksTag() async throws {
        let s = await makeStore()
        await s.signIn(as: Seed.jae)
        var t = try await s.team(Seed.jlc)
        t.about = "New about"
        t.tag = "SJS"
        await #expect(throws: WaypointsError.conflict("tag")) { try await s.updateTeam(t) }
        t.tag = "JLC"
        let forged = Team(id: t.id, ownerID: Seed.me, name: t.name, tag: t.tag, about: t.about, inviteCode: t.inviteCode)
        let saved = try await s.updateTeam(forged)
        #expect(saved.ownerID == Seed.jae && saved.about == "New about" && saved.memberCount == 4)
        await #expect(throws: WaypointsError.notFound) { try await s.updateTeam(Team(ownerID: Seed.jae, name: "x", tag: "XX")) }
    }

    @Test func channelsAndDeleteTeam() async throws {
        let s = await makeStore()
        let new = Channel(teamID: Seed.jlc, name: "track-days", kind: .text, sort: 4)
        await #expect(throws: WaypointsError.forbidden) { try await s.saveChannel(new) }
        await s.signIn(as: Seed.jae)
        _ = try await s.saveChannel(new)
        #expect(try await s.channel(new.id).name == "track-days")
        await #expect(throws: WaypointsError.invalid("name")) {
            try await s.saveChannel(Channel(teamID: Seed.jlc, name: "", kind: .text))
        }
        var moved = new
        moved = Channel(id: new.id, teamID: Seed.sjs, name: "x", kind: .text)
        await #expect(throws: WaypointsError.forbidden) { try await s.saveChannel(moved) }
        try await s.deleteChannel(new.id)
        await #expect(throws: WaypointsError.notFound) { try await s.deleteChannel(new.id) }
        await s.signIn(as: Seed.me)
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteTeam(Seed.jlc) }
        await s.signIn(as: Seed.jae)
        try await s.deleteTeam(Seed.jlc)
        await #expect(throws: WaypointsError.notFound) { try await s.team(Seed.jlc) }
        await s.signIn(as: Seed.me)
        #expect(try await s.myTeams().map(\.tag) == ["SJS"])
        await #expect(throws: WaypointsError.forbidden) { try await s.messages(in: .channel(S.jlcGeneral), before: nil, limit: 10) }
        await #expect(throws: WaypointsError.notFound) { try await s.deleteTeam(Seed.jlc) }
    }

    @Test func standings() async throws {
        let s = await makeStore()
        let list = try await s.standings(including: nil)
        // JLC: Maya 9 + Jae 14 + Lena 6 + Devon 0 = 29; SJS: Maya 9 + Rosa 11 + Sam 4 = 24; DVM (private) hidden.
        #expect(list.map(\.tag) == ["JLC", "SJS"] && list.map(\.score) == [29, 24] && list.map(\.rank) == [1, 2])
        await s.signIn(as: Seed.theo)
        let theo = try await s.standings(including: nil)
        #expect(theo.map(\.tag) == ["JLC", "SJS", "DVM"] && theo.last?.rank == 3)
    }
}

@Suite struct PreviewMessageTests {
    @Test func readSendAndLive() async throws {
        let s = await makeStore()
        let general = MessageTarget.channel(S.jlcGeneral)
        #expect(try await s.messages(in: general, before: nil, limit: 2).map(\.id.raw) == [5, 4])
        #expect(try await s.messages(in: general, before: MessageID(raw: 3), limit: 10).map(\.id.raw) == [2, 1])
        await #expect(throws: WaypointsError.forbidden) { try await s.messages(in: .channel(S.dvmGeneral), before: nil, limit: 5) }
        var live = await s.live(general).makeAsyncIterator()
        let sent = try await s.send("On my way", attachmentPath: nil, to: general)
        #expect(sent.id.raw == 9 && sent.authorID == Seed.me)
        #expect(await live.next()?.id == sent.id)
        await #expect(throws: WaypointsError.invalid("body")) { try await s.send("", attachmentPath: nil, to: general) }
        await #expect(throws: WaypointsError.invalid("body")) {
            try await s.send(String(repeating: "x", count: 2001), attachmentPath: nil, to: general)
        }
        _ = try await s.send("", attachmentPath: "me/photo.jpg", to: general)
        await #expect(throws: WaypointsError.forbidden) { try await s.send("hi", attachmentPath: nil, to: .channel(S.dvmGeneral)) }
        for i in 0..<3 { _ = try await s.send("\(i)", attachmentPath: nil, to: general) }
        await #expect(throws: WaypointsError.rateLimited) { try await s.send("sixth", attachmentPath: nil, to: general) }
    }

    @Test func softDeleteAuthorOrModerator() async throws {
        let s = await makeStore()
        let general = MessageTarget.channel(S.jlcGeneral)
        await #expect(throws: WaypointsError.forbidden) { try await s.delete(MessageID(raw: 1)) }   // Jae's
        await #expect(throws: WaypointsError.notFound) { try await s.delete(MessageID(raw: 999)) }
        var live = await s.live(general).makeAsyncIterator()
        try await s.delete(MessageID(raw: 4))   // your own
        #expect(await live.next()?.deletedAt != nil)
        await s.signIn(as: Seed.jae)   // the owner holds Delete messages
        try await s.delete(MessageID(raw: 3))
        #expect(try await s.messages(in: general, before: nil, limit: 10).filter { $0.deletedAt != nil }.map(\.id.raw) == [4, 3])
        await s.signIn(as: Seed.jae)
        await #expect(throws: WaypointsError.notFound) { try await s.delete(MessageID(raw: 6)) }   // a DM Jae is not in
    }

    @Test func unreadCountsAndMarkers() async throws {
        let s = await makeStore()
        // Unread: four channel messages by others, two DM messages by Devon.
        var unread = await s.unreadCount().makeAsyncIterator()
        #expect(await unread.next() == 6)
        #expect(try await s.unreadCounts(in: [S.jlcGeneral, S.dvmGeneral, Seed.channels[1].id]) == [S.jlcGeneral: 4])
        try await s.markRead(.channel(S.jlcGeneral), upTo: MessageID(raw: 3))
        #expect(await unread.next() == 3)
        try await s.markRead(.channel(S.jlcGeneral), upTo: MessageID(raw: 1))   // markers never move back
        #expect(await unread.next() == 3)
        #expect(try await s.unreadCounts(in: [S.jlcGeneral]) == [S.jlcGeneral: 1])
        #expect(try await s.threads().first?.unreadCount == 2)
        await #expect(throws: WaypointsError.forbidden) { try await s.markRead(.channel(S.dvmGeneral), upTo: MessageID(raw: 1)) }
        // Devon's soft-deleted message stops counting.
        await s.signIn(as: Seed.devon)
        try await s.delete(MessageID(raw: 8))
        await s.signIn(as: Seed.me)
        #expect(try await s.threads().first?.unreadCount == 1)
    }

    @Test func unreadCapsAt99() async throws {
        let s = await makeStore()
        await s.flood(.channel(S.jlcGeneral), from: Seed.jae, count: 120)
        #expect(try await s.unreadCounts(in: [S.jlcGeneral]) == [S.jlcGeneral: 99])
    }

    @Test func threadsFollowBlocks() async throws {
        let s = await makeStore()
        let thread = try await s.threads()
        #expect(thread.map(\.id) == [S.dm] && thread[0].lastMessage?.id.raw == 8)
        #expect(try await s.openThread(with: Seed.devon, listing: nil).id == S.dm)
        await #expect(throws: WaypointsError.invalid("user")) { try await s.openThread(with: Seed.me, listing: nil) }
        try await s.block(Seed.devon)
        #expect(try await s.threads().isEmpty)
        await #expect(throws: WaypointsError.forbidden) { try await s.messages(in: .thread(S.dm), before: nil, limit: 5) }
        await #expect(throws: WaypointsError.forbidden) { try await s.openThread(with: Seed.devon, listing: nil) }
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.forbidden) { try await s.send("hello?", attachmentPath: nil, to: .thread(S.dm)) }
    }

    @Test func listingThreadsNeedTheSeller() async throws {
        let s = await makeStore()
        let jaesListing = Seed.listings[1].id
        let thread = try await s.openThread(with: Seed.jae, listing: jaesListing)
        #expect(thread.kind == .listing && thread.listingID == jaesListing && thread.id != S.dm)
        #expect(try await s.openThread(with: Seed.jae, listing: jaesListing).id == thread.id)
        await #expect(throws: WaypointsError.forbidden) { try await s.openThread(with: Seed.devon, listing: jaesListing) }
        await #expect(throws: WaypointsError.notFound) { try await s.openThread(with: Seed.jae, listing: ListingID()) }
    }

    @Test func reactionsCountPeopleAndHideBlocked() async throws {
        let s = await makeStore()
        let r = try await s.reactions(for: [MessageID(raw: 1), MessageID(raw: 6), MessageID(raw: 2)])
        #expect(r[MessageID(raw: 1)] == [ReactionCount(reaction: .fire, count: 2, mine: true),
                                         ReactionCount(reaction: .thumbsUp, count: 1, mine: false)])
        #expect(r[MessageID(raw: 6)] == [ReactionCount(reaction: .heart, count: 1, mine: true)])
        #expect(r[MessageID(raw: 2)] == nil)
        try await s.setReaction(.fire, on: MessageID(raw: 1), to: true)   // idempotent
        try await s.setReaction(.fire, on: MessageID(raw: 1), to: false)
        try await s.setReaction(.fire, on: MessageID(raw: 1), to: false)
        #expect(try await s.reactions(for: [MessageID(raw: 1)])[MessageID(raw: 1)]?.first == ReactionCount(reaction: .fire, count: 1, mine: false))
        try await s.block(Seed.lena)
        #expect(try await s.reactions(for: [MessageID(raw: 1)])[MessageID(raw: 1)] == [ReactionCount(reaction: .fire, count: 1, mine: false)])
        await #expect(throws: WaypointsError.forbidden) { try await s.setReaction(.laugh, on: MessageID(raw: 3), to: true) }  // Lena's
        await #expect(throws: WaypointsError.notFound) { try await s.setReaction(.laugh, on: MessageID(raw: 999), to: true) }
        try await s.delete(MessageID(raw: 4))
        await #expect(throws: WaypointsError.forbidden) { try await s.setReaction(.laugh, on: MessageID(raw: 4), to: true) }
        // Devon sees Maya's heart; the counts are per viewer.
        await s.signIn(as: Seed.devon)
        #expect(try await s.reactions(for: [MessageID(raw: 6)])[MessageID(raw: 6)] == [ReactionCount(reaction: .heart, count: 1, mine: false)])
    }

    @Test func mutesExpire() async throws {
        let s = await makeStore()
        let thread = MuteTarget.thread(S.dm), team = MuteTarget.team(Seed.jlc), user = MuteTarget.user(Seed.jae)
        try await s.setMute(thread, for: .eightHours)
        try await s.setMute(team, for: .untilTurnedOn)
        try await s.setMute(user, for: .week)
        #expect(try await s.mutes() == [thread, team, user])
        try await s.setMute(user, for: nil)
        #expect(try await s.mutes() == [thread, team])
        await s.expireMute(thread)
        #expect(try await s.mutes() == [team])
        await s.setSession(nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.mutes() }
    }
}

@Suite struct PreviewPostTests {
    @Test func feedsPaginateAndDecorate() async throws {
        let s = await makeStore()
        let first = try await s.forYou(after: nil, limit: 3)
        #expect(first.items.count == 3 && first.next != nil)
        let second = try await s.forYou(after: first.next, limit: 3)
        #expect(second.items.count == 1 && second.next == nil)
        #expect(Set((first.items + second.items).map(\.id)) == Set(Seed.posts.map(\.id)))
        // Maya's home region (South Jersey) posts rank first.
        #expect(first.items[0].authorID == Seed.me)
        try await s.like(Seed.posts[0].id)
        #expect(try await s.post(Seed.posts[0].id).likedByMe)
        #expect(try await s.followingFeed(after: nil, limit: 10).items.isEmpty)
        try await s.follow(Seed.jae)
        try await s.follow(Seed.nina)
        let following = try await s.followingFeed(after: nil, limit: 1)
        #expect(following.items.map(\.authorID) == [Seed.jae] && following.next == PageCursor(raw: "1"))
        #expect(try await s.followingFeed(after: following.next, limit: 5).items.map(\.authorID) == [Seed.nina])
        #expect(try await s.followingCount() == 2)
    }

    @Test func hideAndBlockKeepPostsOut() async throws {
        let s = await makeStore()
        try await s.hidePost(Seed.posts[1].id)
        #expect(!(try await s.forYou(after: nil, limit: 10)).items.contains { $0.id == Seed.posts[1].id })
        await s.signIn(as: Seed.devon)   // hidden for Maya only
        #expect(try await s.forYou(after: nil, limit: 10).items.contains { $0.id == Seed.posts[1].id })
        try await s.block(Seed.theo)
        #expect(!(try await s.forYou(after: nil, limit: 10)).items.contains { $0.authorID == Seed.theo })
        #expect(try await s.posts(by: Seed.theo).isEmpty)
        await #expect(throws: WaypointsError.notFound) { try await s.post(Seed.posts[2].id) }
        await #expect(throws: WaypointsError.notFound) { try await s.like(Seed.posts[2].id) }
        await #expect(throws: WaypointsError.forbidden) { try await s.addComment("x", to: Seed.posts[2].id) }
        #expect(try await s.comments(on: Seed.posts[2].id).isEmpty)
        await s.signIn(as: Seed.theo)   // both ways
        #expect(!(try await s.forYou(after: nil, limit: 10)).items.contains { $0.authorID == Seed.devon })
    }

    @Test func createPostRules() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.invalid("caption")) { try await s.createPost(photoPost(String(repeating: "c", count: 151))) }
        await #expect(throws: WaypointsError.invalid("media")) {
            try await s.createPost(NewPost(videoPath: nil, posterPath: "x", caption: "", durationMs: 0))
        }
        await #expect(throws: WaypointsError.forbidden) { try await s.createPost(photoPost(car: S.e46)) }
        await s.signIn(as: Seed.theo)
        let hidden = try await s.createMeet(meetDraft(visibility: .friends))
        await s.signIn(as: Seed.me)
        await #expect(throws: WaypointsError.forbidden) { try await s.createPost(photoPost(meet: hidden.id)) }
        let seven = NewPost(videoPath: nil, photoPaths: (1...7).map { "p\($0)" }, posterPath: "p1", caption: "", durationMs: 0)
        let post = try await s.createPost(seven)
        #expect(post.photoPaths.count == Post.maxPhotos && post.authorID == Seed.me)
        let tagged = try await s.createPost(photoPost(car: S.mustang, meet: S.coffee))
        #expect(try await s.postsFromMeet(S.coffee).map(\.id) == [tagged.id])
        for _ in 0..<8 { _ = try await s.createPost(photoPost()) }
        await #expect(throws: WaypointsError.rateLimited) { try await s.createPost(photoPost()) }
    }

    @Test func captionAndDeleteAuthorOnly() async throws {
        let s = await makeStore()
        let mine = Seed.posts[3].id, jaes = Seed.posts[0].id
        #expect(try await s.updateCaption(mine, caption: "Down 1.5 inches").caption == "Down 1.5 inches")
        await #expect(throws: WaypointsError.invalid("caption")) { try await s.updateCaption(mine, caption: String(repeating: "c", count: 151)) }
        await #expect(throws: WaypointsError.forbidden) { try await s.updateCaption(jaes, caption: "mine") }
        await #expect(throws: WaypointsError.notFound) { try await s.updateCaption(PostID(), caption: "") }
        await #expect(throws: WaypointsError.forbidden) { try await s.deletePost(jaes) }
        try await s.deletePost(mine)
        await #expect(throws: WaypointsError.notFound) { try await s.post(mine) }
        await #expect(throws: WaypointsError.notFound) { try await s.deletePost(mine) }
    }

    @Test func likesAndCommentsKeepCounts() async throws {
        let s = await makeStore()
        let id = Seed.posts[0].id
        let likes = Seed.posts[0].likeCount, comments = Seed.posts[0].commentCount
        try await s.like(id); try await s.like(id)
        #expect(try await s.post(id).likeCount == likes + 1)
        try await s.unlike(id); try await s.unlike(id)
        #expect(try await s.post(id).likeCount == likes)
        #expect(!(try await s.post(id).likedByMe))
        let c = try await s.addComment("Clean bay", to: id)
        #expect(try await s.post(id).commentCount == comments + 1)
        await #expect(throws: WaypointsError.invalid("body")) { try await s.addComment("", to: id) }
        await #expect(throws: WaypointsError.forbidden) { try await s.addComment("x", to: PostID()) }
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteComment(c.id) }
        await s.signIn(as: Seed.jae)   // the post's author removes it
        try await s.deleteComment(c.id)
        #expect(try await s.post(id).commentCount == comments)
        await #expect(throws: WaypointsError.notFound) { try await s.deleteComment(c.id) }
        for i in 0..<30 { _ = try await s.addComment("c\(i)", to: id) }
        await #expect(throws: WaypointsError.rateLimited) { try await s.addComment("more", to: id) }
    }

    @Test func follows() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.invalid("followee")) { try await s.follow(Seed.me) }
        try await s.follow(Seed.jae); try await s.follow(Seed.jae)
        #expect(try await s.isFollowing(Seed.jae))
        #expect(try await s.followingCount() == 1)
        try await s.unfollow(Seed.jae)
        #expect(!(try await s.isFollowing(Seed.jae)))
    }
}

@Suite struct PreviewShowdownTests {
    @Test func enterAndWithdrawOwnCarsOnly() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.conflict("entry")) { try await s.enter(S.mustang, class: .built) }
        await #expect(throws: WaypointsError.forbidden) { try await s.enter(S.e46, class: .street) }
        await #expect(throws: WaypointsError.forbidden) { try await s.withdraw(S.civic) }
        let car = try await s.createCar(NewCar(year: 2022, make: "Subaru", model: "BRZ"))
        await #expect(throws: WaypointsError.forbidden) { try await s.enter(car.id, class: .street) }   // needs a photo
        _ = try await s.addPhoto(to: car.id, media: StoredMedia(bucket: .cars, path: "brz.jpg"))
        let entry = try await s.enter(car.id, class: .street)
        #expect(entry.rating == 1200 && entry.wins == 0)
        try await s.withdraw(car.id)
        #expect(try await s.entry(for: car.id) == nil)
    }

    @Test func pairsAreFairAndNeverYours() async throws {
        let s = await makeStore()
        for _ in 0..<20 {
            let pair = try await s.nextPair(in: .built)!
            #expect(pair.left.car.ownerID != Seed.me && pair.right.car.ownerID != Seed.me)
            #expect(pair.left.entry.showdownClass == .built && abs(pair.left.entry.rating - pair.right.entry.rating) <= 150)
        }
        try await s.vote(winner: S.civic, loser: Seed.car(11))
        #expect(try await s.nextPair(in: .built) == nil)   // the one pair not including Maya is judged
        #expect(try await s.nextPair(in: .show) == nil)
    }

    @Test func voteRules() async throws {
        let s = await makeStore()
        let z = Seed.car(11)
        let before = try await s.entry(for: S.civic)!, loserBefore = try await s.entry(for: z)!
        try await s.vote(winner: S.civic, loser: z)
        let after = try await s.entry(for: S.civic)!, loserAfter = try await s.entry(for: z)!
        let expected = 1 / (1 + pow(10, Double(loserBefore.rating - before.rating) / 400))
        let delta = Int((24 * (1 - expected)).rounded())
        #expect(after.rating == before.rating + delta && loserAfter.rating == loserBefore.rating - delta)
        #expect(after.wins == before.wins + 1 && loserAfter.losses == loserBefore.losses + 1)
        await #expect(throws: WaypointsError.conflict("vote")) { try await s.vote(winner: z, loser: S.civic) }  // same pair either way
        await #expect(throws: WaypointsError.forbidden) { try await s.vote(winner: S.mustang, loser: S.civic) }
        await #expect(throws: WaypointsError.invalid("pair")) { try await s.vote(winner: S.civic, loser: S.civic) }
        await #expect(throws: WaypointsError.invalid("class")) { try await s.vote(winner: S.wrx, loser: S.camaro) }
        // A failed vote leaves no row behind (the old store recorded the pair before checking).
        await #expect(throws: WaypointsError.notFound) { try await s.vote(winner: S.e46, loser: S.supra) }
        try await s.enterForTest(S.e46, .street); try await s.enterForTest(S.supra, .street)
        try await s.vote(winner: S.e46, loser: S.supra)
    }

    @Test func rankingsByRating() async throws {
        let s = await makeStore()
        let street = try await s.rankings(in: .street, period: .week, limit: 2)
        #expect(street.map(\.entry.rating) == [1240, 1201])
        #expect(street[0].owner.userID == Seed.lena && !street[0].photos.isEmpty)
    }
}

@Suite struct PreviewMarketTests {
    @Test func browseFilters() async throws {
        let s = await makeStore()
        func ids(_ f: ListingFilter) async throws -> Set<ListingID> { Set(try await s.listings(f, after: nil, limit: 50).items.map(\.id)) }
        let all = try await ids(ListingFilter())
        #expect(all.count == Seed.listings.count)
        #expect(try await ids(ListingFilter(kind: .car)) == [Seed.listings[2].id, Seed.listings[8].id])
        #expect(try await ids(ListingFilter(kind: .wanted)).count == 2)
        #expect(try await ids(ListingFilter(category: .brakes)) == [Seed.listings[7].id])
        #expect(try await ids(ListingFilter(minPriceCents: 800_000)) == [Seed.listings[2].id, Seed.listings[8].id])
        #expect(try await ids(ListingFilter(maxPriceCents: 35_000)) == [Seed.listings[3].id])
        #expect(try await ids(ListingFilter(query: "TPMS")) == [Seed.listings[0].id])   // description match
        #expect(try await ids(ListingFilter(conditions: [.new])).isEmpty)
        // Fitment: make, model, and overlapping years (case-insensitive).
        #expect(try await ids(ListingFilter(fits: Fitment(make: "ford", model: "mustang", yearFrom: 2016, yearTo: 2016)))
            == [Seed.listings[0].id, Seed.listings[7].id])
        #expect(try await ids(ListingFilter(fits: Fitment(make: "Ford", yearFrom: 2019, yearTo: 2019))).count == 3)
        #expect(try await ids(ListingFilter(fits: Fitment(make: "Honda", model: "Civic", yearFrom: 2001))).isEmpty)
        let page = try await s.listings(ListingFilter(), after: nil, limit: 4)
        #expect(page.items.count == 4 && page.next == PageCursor(raw: "4"))
        let last = try await s.listings(ListingFilter(), after: PageCursor(raw: "8"), limit: 4)
        #expect(last.items.count == 2 && last.next == nil)
    }

    @Test func expiredAndInactiveLeaveBrowse() async throws {
        let s = await makeStore()
        await s.ageListing(Seed.listings[2].id, days: 91)
        #expect(!(try await s.listings(ListingFilter(), after: nil, limit: 50)).items.contains { $0.id == Seed.listings[2].id })
        #expect(try await s.activeListing(forCar: S.miata) == nil)
        await s.signIn(as: Seed.lena)
        try await s.relist(Seed.listings[2].id)
        #expect(try await s.activeListing(forCar: S.miata)?.id == Seed.listings[2].id)
        try await s.setStatus(.sold, for: Seed.listings[2].id)
        #expect(try await s.activeListing(forCar: S.miata) == nil)
        await #expect(throws: WaypointsError.notFound) { try await s.relist(Seed.listings[2].id) }   // sold stays sold
        #expect(try await s.listings(by: Seed.lena).first?.status == .sold)   // the seller still sees it
    }

    @Test func createUpdateOwnerOnly() async throws {
        let s = await makeStore()
        let draft = ListingDraft(kind: .part, title: "Ford Performance strut brace", priceCents: 15_000, condition: .used,
                                 description: "", carID: S.mustang, region: "Cherry Hill", photoPaths: ["a.jpg", "b.jpg"], category: .suspension)
        let l = try await s.createListing(draft)
        #expect(l.sellerID == Seed.me && l.photos.map(\.sort) == [0, 1] && l.updatedAt != nil)
        var bad = draft
        bad.carID = S.e46
        await #expect(throws: WaypointsError.forbidden) { try await s.createListing(bad) }
        bad = draft; bad.title = ""
        await #expect(throws: WaypointsError.invalid("title")) { try await s.createListing(bad) }
        bad = draft; bad.priceCents = -1
        await #expect(throws: WaypointsError.invalid("price_cents")) { try await s.createListing(bad) }
        var edit = l
        edit.priceCents = 12_000
        edit.createdAt = .distantPast
        let saved = try await s.updateListing(edit)
        #expect(saved.priceCents == 12_000 && saved.createdAt == l.createdAt)
        let theirs = try await s.listing(Seed.listings[1].id)
        await #expect(throws: WaypointsError.forbidden) { try await s.updateListing(theirs) }
        await #expect(throws: WaypointsError.forbidden) { try await s.setStatus(.removed, for: theirs.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.setStatus(.removed, for: ListingID()) }
        await #expect(throws: WaypointsError.notFound) { try await s.relist(theirs.id) }
        for i in 0..<8 { var d = draft; d.title = "Part \(i)"; d.carID = nil; _ = try await s.createListing(d) }
        await #expect(throws: WaypointsError.rateLimited) { try await s.createListing(draft) }
    }

    @Test func savesNewestFirst() async throws {
        let s = await makeStore()
        try await s.save(Seed.listings[1].id)
        try await s.save(Seed.listings[4].id)
        try await s.save(Seed.listings[1].id)   // saving again keeps the first time
        #expect(try await s.savedListings().map(\.id) == [Seed.listings[4].id, Seed.listings[1].id])
        #expect(try await s.savedListings().allSatisfy(\.savedByMe))
        #expect(try await s.listing(Seed.listings[1].id).savedByMe)
        await #expect(throws: WaypointsError.notFound) { try await s.save(ListingID()) }
        try await s.unsave(Seed.listings[1].id)
        #expect(try await s.savedListings().map(\.id) == [Seed.listings[4].id])
        await s.signIn(as: Seed.devon)
        #expect(try await s.savedListings().isEmpty)
        #expect(!(try await s.listing(Seed.listings[4].id).savedByMe))
    }
}

@Suite struct PreviewGuideTests {
    @Test func lookupsSearchAndVotes() async throws {
        let s = await makeStore()
        #expect(try await s.guidesForMake("Subaru").map(\.task) == ["Brake fluid flush", "Downpipe install"])
        #expect(try await s.guides(forModel: "Ford", model: "Mustang").count == 2)
        #expect(try await s.guides(forModel: "Ford", model: "Focus").isEmpty)
        #expect(try await s.search("INSTALL").count == 3)
        #expect(try await s.search("").count == 5)
        let id = try await s.search("oil")[0].id
        try await s.vote(id); try await s.vote(id)
        let g = try await s.guide(id)
        #expect(g.votedByMe && g.votesCount == 62)
        try await s.unvote(id)
        #expect(try await s.guide(id).votesCount == 61)
        await #expect(throws: WaypointsError.notFound) { try await s.guide(GuideID()) }
        await #expect(throws: WaypointsError.notFound) { try await s.vote(GuideID()) }
        await s.setSession(nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.search("oil") }
    }
}

extension PreviewStore {
    func flood(_ target: MessageTarget, from user: UserID, count: Int) {
        let start = (messages.map(\.id.raw).max() ?? 0) + 1
        messages += (0..<Int64(count)).map { Message(id: MessageID(raw: start + $0), target: target, authorID: user, body: "x") }
    }
    func expireMute(_ target: MuteTarget) { mutes[target] = .now.addingTimeInterval(-1) }
    func ageListing(_ id: ListingID, days: Double) { listings[id]?.updatedAt = .now.addingTimeInterval(-days * 86_400) }
    func enterForTest(_ car: CarID, _ cls: ShowdownClass) throws { showdown[car] = ShowdownEntry(carID: car, showdownClass: cls) }
}
