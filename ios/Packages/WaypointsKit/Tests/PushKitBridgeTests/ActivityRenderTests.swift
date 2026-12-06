import Foundation
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import Core
@testable import PushKitBridge

/// Activity that fails, or answers with given rows.
private actor FakeActivity: ActivityRepository {
    var rows: [ActivityItem]?
    private(set) var markedRead = 0
    init(_ rows: [ActivityItem]?) { self.rows = rows }
    func set(_ rows: [ActivityItem]?) { self.rows = rows }
    func recent(limit: Int) async throws -> [ActivityItem] {
        guard let rows else { throw WaypointsError.offline }
        return rows
    }
    func markAllRead() async throws { markedRead += 1 }
    func unreadCount() async -> AsyncStream<Int> { AsyncStream { $0.finish() } }
}

@MainActor
private func env(_ activity: any ActivityRepository, store: PreviewStore = PreviewStore(), router: any Router = PreviewRouter())
    -> AppEnvironment {
    let e = PreviewEnvironment.make(store: store, router: router)
    return AppEnvironment(auth: e.auth, profiles: e.profiles, garage: e.garage, friends: e.friends, meets: e.meets,
                          reports: e.reports, teams: e.teams, messages: e.messages, posts: e.posts, showdown: e.showdown,
                          market: e.market, spots: e.spots, roads: e.roads, progress: e.progress, media: e.media,
                          realtime: e.realtime, location: e.location, gateway: e.gateway, catalog: e.catalog,
                          safety: e.safety, router: router, activity: activity, guides: e.guides)
}

/// One row of every kind, read and unread, with and without a link.
private let everyKind: [ActivityItem] = ActivityKind.allCases.enumerated().map { i, kind in
    ActivityItem(kind: kind, subjectURL: i.isMultiple(of: 3) ? nil : URL(string: "waypoints://profile/\(PreviewSeed.me)"),
                 title: "Row \(i)", body: i.isMultiple(of: 2) ? "Body" : nil,
                 readAt: i.isMultiple(of: 2) ? .now : nil, createdAt: .now.addingTimeInterval(Double(-i) * 3600))
}

@MainActor @Suite(.serialized) struct ActivityStateTests {
    @Test func failureShowsTheErrorStateUntilARetryWorks() async {
        let fake = FakeActivity(nil)
        let model = ActivityModel(env: env(fake))
        await model.load()
        #expect(model.phase == .failed && model.items.isEmpty)
        await fake.set(everyKind)
        await model.load()
        #expect(model.phase == .loaded && model.items.count == everyKind.count)
        #expect(await fake.markedRead == 1)
        // A failed refresh keeps the rows on screen.
        await fake.set(nil)
        await model.load()
        #expect(model.phase == .loaded && model.items.count == everyKind.count)
    }

    @Test func allReadDoesNotMarkAgain() async {
        let fake = FakeActivity(everyKind.map { var r = $0; r.readAt = .now; return r })
        let model = ActivityModel(env: env(fake))
        await model.load()
        #expect(await fake.markedRead == 0)
    }

    @Test func rowsWithoutALinkOpenNothing() async {
        let router = PreviewRouter()
        let model = ActivityModel(env: env(FakeActivity(everyKind), router: router))
        await model.load()
        for item in model.items { model.open(item) }
        #expect(router.opened.count == everyKind.filter { $0.subjectURL != nil }.count)
    }

    @Test func everyStateRenders() async {
        for rows in [nil, [], everyKind] as [[ActivityItem]?] {
            await render(NavigationStack { ActivityScreen(env: env(FakeActivity(rows))) }, for: 0.4)
        }
        await render(NavigationStack { ActivityScreen(env: PreviewEnvironment.make()) }, for: 0.4)
    }
}

@MainActor @Suite(.serialized) struct PushRegistrationTests {
    @Test func notificationPayloadsBecomeRoutes() {
        let me = PreviewSeed.me
        #expect(PushKitBridge.route(from: ["url": "waypoints://profile/\(me)"]) == .profile(me))
        #expect(PushKitBridge.route(from: ["url": "waypoints://nowhere"]) == nil)
        #expect(PushKitBridge.route(from: ["url": 7]) == nil)
        #expect(PushKitBridge.route(from: [:]) == nil)
    }

    @Test func registersActivityAndTheDeviceToken() async throws {
        let store = PreviewStore()
        let registry = FeatureRegistry()
        let environment = env(PreviewActivity(), store: store)
        PushKitBridge.register(in: registry, env: environment)
        #expect(registry.presentation(for: .activity) == .push(tab: .garage))
        #expect(registry.view(for: .activity) != nil)
        // The test runner is not an app bundle: notifications are skipped rather than crashing.
        #expect(PushKitBridge.notificationCenter == nil)
        PushKitBridge.didRegister(deviceToken: Data([0x0a, 0xff, 0x00]))
        #expect(await eventually(async: { await store.deviceTokens[PreviewSeed.me]?.contains("0aff00") == true }))
        await PushKitBridge.registerIfAllowed()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await spin(0.2)
    }
}
