import SwiftUI
import Testing
@testable import Core
@testable import VoiceFeature

@MainActor
@Suite(.serialized) struct VoiceSessionTests {
    let voice = PreviewSeed.channels.first { $0.teamID == PreviewSeed.jlc && $0.kind == .voice }!
    let text = PreviewSeed.channels.first { $0.teamID == PreviewSeed.jlc && $0.kind == .text }!

    @Test func aTextChannelIsForbiddenAndReadsAsNotInTheTeam() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        await session.join(.channel(text.id))
        #expect(session.phase == .failed("You're not in this team."))
        #expect(session.current == .channel(text.id))
        #expect(session.title == text.name)
        // A failure stays on screen through leave.
        await session.leave()
        #expect(session.phase == .failed("You're not in this team."))
        #expect(session.speakers.isEmpty)
    }

    @Test func signedOutIsUnavailable() async {
        let session = VoiceSession(env: PreviewEnvironment.make(signedIn: false))
        await session.join(.convoy(ConvoyID(raw: "c1")))
        #expect(session.title == "Convoy")
        #expect(session.phase == .failed("Voice is unavailable right now. Try again later."))
    }

    @Test func anUnreachableRoomFails() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        await session.join(.channel(voice.id))
        #expect(session.title == voice.name)
        if case .failed = session.phase {} else { Issue.record("expected failed, got \(session.phase)") }
    }

    @Test func muteWithoutARoomDoesNothing() async {
        let session = VoiceSession(env: PreviewEnvironment.make())
        await session.toggleMute()
        #expect(session.muted && !session.micDenied)
    }

    @Test func reportOpensTheReportSheetForAChannelSpeaker() async {
        let router = PreviewRouter()
        let session = VoiceSession(env: PreviewEnvironment.make(store: PreviewStore(), router: router))
        let devon = Speaker(id: PreviewSeed.devon.description, name: "Devon", speaking: false, muted: true)
        // No room: nothing to report against.
        await session.report(devon)
        #expect(router.opened.isEmpty)
        session.current = .channel(voice.id)
        await session.report(devon)
        await session.report(Speaker(id: "not-a-uuid", name: "?", speaking: false, muted: true))
        #expect(router.opened == [.reportContent(.user(PreviewSeed.devon))])
        // A convoy identity is a realtime uid, resolved through the profile.
        session.current = .convoy(ConvoyID(raw: "c1"))
        let profile = PreviewSeed.profiles.first { $0.userID == PreviewSeed.jae }!
        await session.report(Speaker(id: String(profile.uid), name: "Jae", speaking: true, muted: false))
        await session.report(Speaker(id: "x", name: "?", speaking: false, muted: false))
        #expect(router.opened.last == .reportContent(.user(PreviewSeed.jae)))
        #expect(router.opened.count == 2)
    }
}

@MainActor
@Suite(.serialized) struct VoiceSheetTests {
    @Test func routesResolve() {
        let registry = FeatureRegistry()
        VoiceFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.presentation(for: .voice(ChannelID())) == .sheet)
        #expect(registry.presentation(for: .convoyVoice(ConvoyID(raw: "c1"))) == .sheet)
        #expect(registry.view(for: .voice(ChannelID())) != nil)
        #expect(registry.view(for: .convoyVoice(ConvoyID(raw: "c1"))) != nil)
        #expect(registry.routes[.voice]?.view(.settings) == nil)
        #expect(registry.routes[.convoyVoice]?.view(.settings) == nil)
    }

    @Test func everyPhaseRenders() async {
        let session = VoiceSession(env: PreviewEnvironment.make(signedIn: false))
        session.title = "Garage"
        session.speakers = [Speaker(id: "me", name: "You", speaking: true, muted: false),
                            Speaker(id: "a", name: "Devon", speaking: false, muted: true),
                            Speaker(id: "b", name: "Jae", speaking: false, muted: false)]
        session.micDenied = true
        for room in [VoiceRoom.channel(ChannelID()), .convoy(ConvoyID(raw: "c1"))] {
            await render(Color.clear.sheet(isPresented: .constant(true)) { VoiceSheet(session: session, room: room) }, for: 0.4)
        }
        for phase in [VoiceSession.Phase.connecting, .live, .reconnecting, .idle, .failed("Nope")] {
            session.phase = phase
            session.muted = phase != .live
            await render(VoiceSheet(session: session, room: .convoy(ConvoyID(raw: "c1"))), for: 0.05)
        }
        await render(RoutePicker().frame(width: 44, height: 44), for: 0.05)
    }
}
