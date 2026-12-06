import SwiftUI
import Testing
@testable import Core
@testable import VoiceFeature

/// The preview feed plus events a test pushes.
actor PushRealtime: RealtimeService {
    let inner = PreviewRealtimeService()
    private var sinks: [UUID: AsyncStream<ServerEvent>.Continuation] = [:]
    func push(_ event: ServerEvent) { for s in sinks.values { s.yield(event) } }
    var listeners: Int { sinks.count }
    func events() async -> AsyncStream<ServerEvent> {
        let (stream, c) = AsyncStream<ServerEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        sinks[id] = c
        c.onTermination = { _ in Task { await self.drop(id) } }
        return stream
    }
    private func drop(_ id: UUID) { sinks[id] = nil }
    func connectionState() async -> AsyncStream<ConnectionState> { await inner.connectionState() }
    func setViewport(_ region: MapRegion) async {}
    func send(_ sample: LocationSample) async {}
    func joinConvoy(_ id: ConvoyID) async {}
    func leaveConvoy() async {}
    func activeConvoy() async -> AsyncStream<ConvoyState?> { await inner.activeConvoy() }
    func currentConvoy() async -> ConvoyState? { nil }
}

@MainActor
@Suite(.serialized) struct VoiceApplyTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let me = Speaker(id: "me", name: "You", speaking: true, muted: false)

    @Test func connectedGoesLiveAndShowsTheGrid() {
        let session = VoiceSession(env: PreviewEnvironment.make())
        session.apply([me], link: .connected, me: nil, now: now)
        #expect(session.phase == .live)
        #expect(session.speakers == [me])
    }

    @Test func connectingWaitsInPlace() {
        let session = VoiceSession(env: PreviewEnvironment.make())
        session.phase = .connecting
        session.apply([], link: .connecting, me: nil, now: now)
        #expect(session.phase == .connecting)
    }

    @Test func reconnectingHoldsTheClockThenGivesUpWithAToast() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        session.apply([me], link: .reconnecting, me: nil, now: now)
        #expect(session.phase == .reconnecting)
        session.apply([me], link: .reconnecting, me: nil, now: now.addingTimeInterval(10))
        #expect(session.phase == .reconnecting)
        // Back inside the window: live, and the clock resets.
        session.apply([me], link: .connected, me: nil, now: now.addingTimeInterval(11))
        #expect(session.phase == .live)
        session.apply([me], link: .reconnecting, me: nil, now: now.addingTimeInterval(20))
        session.apply([me], link: .reconnecting, me: nil, now: now.addingTimeInterval(36))
        #expect(await until { session.toast != nil })
        #expect(session.phase == .idle)
        #expect(session.speakers.isEmpty)
        #expect(await until(5) { session.closed == 1 })
        // Closing is once per join.
        session.apply([], link: .disconnected, me: nil, now: now)
        await spin(0.2)
        #expect(session.closed == 1)
    }

    @Test func aCleanDisconnectClosesQuietly() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        session.apply([me], link: .disconnected, me: nil, now: now)
        #expect(await until { session.closed == 1 })
        #expect(session.toast == nil)
    }

    @Test func avatarsResolveOncePerIdentityForChannelsAndConvoys() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        _ = try await env.profiles.updateMyProfile(ProfileUpdate(avatarPath: "me.jpg"))
        let session = VoiceSession(env: env)
        // No room yet: nothing to resolve against.
        session.apply([me], link: .connected, me: PreviewSeed.me.description, now: now)
        #expect(session.avatars.isEmpty)
        session.current = .channel(ChannelID())
        let devon = Speaker(id: PreviewSeed.devon.description, name: "Devon", speaking: false, muted: true)
        session.apply([me, devon, Speaker(id: "not-a-user", name: "?", speaking: false, muted: true)],
                      link: .connected, me: PreviewSeed.me.description, now: now)
        #expect(await until { session.avatars["me"] != nil })
        #expect(session.avatars[devon.id] == nil)   // Devon has no avatar
        await session.leave()
        #expect(session.avatars.isEmpty)
        let mine = try await env.profiles.myProfile()
        session.current = .convoy(ConvoyID(raw: "c1"))
        session.apply([me, Speaker(id: "nope", name: "?", speaking: false, muted: true)],
                      link: .connected, me: String(mine.uid), now: now)
        #expect(await until { session.avatars["me"] != nil })
    }

    @Test func theConvoyRoomClosesWhenTheConvoyEnds() async {
        let realtime = PushRealtime()
        let store = PreviewStore()
        let env = AppEnvironment(
            auth: store, profiles: store, garage: store, friends: store, meets: store, reports: store,
            teams: store, messages: store, posts: store, showdown: store, market: store, spots: store,
            roads: store, progress: store, media: store, realtime: realtime, location: PreviewLocationService(), gateway: store,
            catalog: PreviewVehicleCatalogService(), safety: store, router: PreviewRouter(), activity: PreviewActivity(), guides: store)
        let session = VoiceSession(env: env)
        let id = ConvoyID(raw: "c1")
        session.watchConvoy(id)
        #expect(await until { await realtime.listeners == 1 })
        await realtime.push(.convoy(ConvoyState(id: ConvoyID(raw: "other"), leaderUID: 1, memberUIDs: [1], ended: true)))
        await realtime.push(.convoy(ConvoyState(id: id, leaderUID: 1, memberUIDs: [1])))
        await spin(0.2)
        #expect(session.closed == 0)
        await realtime.push(.convoy(ConvoyState(id: id, leaderUID: 1, memberUIDs: [1], ended: true)))
        #expect(await until { session.closed == 1 })
        #expect(session.toast == nil)
    }

    @Test func theStripShowsWhoIsTalkingAndItsButtonsWork() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        session.title = "Garage"
        session.speakers = [me]
        var dismissed = false
        let w = await render(VoiceStrip(session: session) { dismissed = true }, for: 0.2)
        #expect(await tap("Unmute", in: w))
        #expect(session.muted)   // no room: nothing to unmute
        #expect(await tap("Leave", in: w))
        #expect(await until { dismissed })
        session.speakers = [Speaker(id: "me", name: "You", speaking: false, muted: true)]
        session.muted = false
        await render(VoiceStrip(session: session) {}, for: 0.1)
    }

    @Test func theFailedSheetCloses() async {
        let session = VoiceSession(env: PreviewEnvironment.make(signedIn: false))
        session.micDenied = true
        let w = await render(VoiceSheet(session: session, room: .convoy(ConvoyID(raw: "c1"))), for: 0.5)
        #expect(await until { if case .failed = session.phase { true } else { false } })
        await spin(0.2)
        #expect(await tap("Close", in: w))
    }

    @Test func aLiveSheetMutesInPlace() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        let room = VoiceRoom.convoy(ConvoyID(raw: "c1"))
        session.current = room
        session.phase = .live   // join returns at once: already in this room
        let w = await render(VoiceSheet(session: session, room: room), for: 0.3)
        #expect(shows("You're muted", in: w))
        #expect(await tap("Unmute", in: w))
        #expect(session.phase == .live && session.muted)
    }
}
