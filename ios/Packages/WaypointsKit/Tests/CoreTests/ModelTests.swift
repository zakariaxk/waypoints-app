import Foundation
import Testing
@testable import Core

@Suite struct GeoTests {
    @Test func distanceKnownPairs() {
        let a = Coordinate(latitude: 0, longitude: 0)
        #expect(a.distance(to: a) == 0)
        // One degree of latitude on the 6371 km sphere.
        #expect(abs(a.distance(to: Coordinate(latitude: 1, longitude: 0)) - 111_194.93) < 1)
        // Antipodes: half the circumference.
        #expect(abs(a.distance(to: Coordinate(latitude: 0, longitude: 180)) - .pi * 6_371_000) < 1)
        // Symmetric.
        let philly = Coordinate(latitude: 39.9526, longitude: -75.1652), nyc = Coordinate(latitude: 40.7128, longitude: -74.0060)
        #expect(abs(philly.distance(to: nyc) - nyc.distance(to: philly)) < 1e-6)
        #expect(abs(philly.distance(to: nyc) - 129_600) < 1_000)
    }

    @Test func regionGeometry() {
        let r = MapRegion(center: Coordinate(latitude: 40, longitude: -75), latitudeDelta: 2, longitudeDelta: 4)
        #expect(r.minLatitude == 39 && r.maxLatitude == 41 && r.minLongitude == -77 && r.maxLongitude == -73)
        #expect(r.center == Coordinate(latitude: 40, longitude: -75))
        #expect(r.latitudeDelta == 2 && r.longitudeDelta == 4)
        #expect(r.contains(r.center))
        #expect(r.contains(Coordinate(latitude: 39, longitude: -77)))  // edges are inside
        #expect(r.contains(Coordinate(latitude: 41, longitude: -73)))
        #expect(!r.contains(Coordinate(latitude: 41.0001, longitude: -75)))
        #expect(!r.contains(Coordinate(latitude: 40, longitude: -72.9999)))
    }

    @Test func coordinateCodableKeys() throws {
        let data = try JSONEncoder().encode(Coordinate(latitude: 1.5, longitude: -2))
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Double]
        #expect(json == ["latitude": 1.5, "longitude": -2])
    }
}

@Suite struct IdentifierTests {
    @Test func uuidIdentifierRoundTrips() throws {
        let id = UserID()
        #expect(UserID(string: id.description) == id)
        #expect(UserID(string: id.raw.uuidString.uppercased()) == id)
        #expect(UserID(string: "not-a-uuid") == nil)
        #expect(id.description == id.raw.uuidString.lowercased())
        let data = try JSONEncoder().encode([id])
        #expect(String(decoding: data, as: UTF8.self) == "[\"\(id.raw.uuidString)\"]")
        #expect(try JSONDecoder().decode([UserID].self, from: data) == [id])
        #expect(UserID() != UserID())
    }

    @Test func messageAndConvoyIDsEncodeBare() throws {
        let data = try JSONEncoder().encode([MessageID(raw: 42)])
        #expect(String(decoding: data, as: UTF8.self) == "[42]")
        #expect(try JSONDecoder().decode([MessageID].self, from: data) == [MessageID(raw: 42)])
        #expect(MessageID(raw: 1) < MessageID(raw: 2))
        let convoy = try JSONEncoder().encode([ConvoyID(raw: "abc")])
        #expect(String(decoding: convoy, as: UTF8.self) == "[\"abc\"]")
        #expect(try JSONDecoder().decode([ConvoyID].self, from: convoy) == [ConvoyID(raw: "abc")])
    }
}

@Suite struct ModelLogicTests {
    @Test func handles() {
        #expect(Profile.isValidHandle("abc"))
        #expect(Profile.isValidHandle("mayadrives_2019"))
        #expect(Profile.isValidHandle(String(repeating: "a", count: 20)))
        #expect(!Profile.isValidHandle("ab"))
        #expect(!Profile.isValidHandle(String(repeating: "a", count: 21)))
        #expect(!Profile.isValidHandle("Maya"))
        #expect(!Profile.isValidHandle("maya drives"))
        #expect(!Profile.isValidHandle("maya-drives"))
        #expect(!Profile.isValidHandle("josé"))
        #expect(!Profile.isValidHandle("jose\u{301}x"))  // decomposed accent: was accepted by the old range check
        #expect(!Profile.isValidHandle("abc٣"))         // non-ASCII digit
    }

    @Test func privacyNeverPreciseForNearby() {
        #expect(PrivacySettings(nearbyLevel: .precise).nearbyLevel == .approx)
        #expect(PrivacySettings(nearbyLevel: .hidden).nearbyLevel == .hidden)
        #expect(PrivacySettings.defaults == PrivacySettings())
        let now = Date.now
        #expect(!PrivacySettings().isGhost(at: now))
        #expect(PrivacySettings(ghostUntil: now.addingTimeInterval(1)).isGhost(at: now))
        #expect(!PrivacySettings(ghostUntil: now).isGhost(at: now))
    }

    @Test func friendshipAndThreadOther() {
        let a = UserID(), b = UserID()
        #expect(Friendship(requesterID: a, addresseeID: b, status: .pending).other(than: a) == b)
        #expect(Friendship(requesterID: a, addresseeID: b, status: .pending).other(than: b) == a)
        let t = MessageThread(kind: .dm, aID: a, bID: b)
        #expect(t.other(than: a) == b && t.other(than: b) == a)
    }

    @Test func carLabels() {
        let car = Car(ownerID: UserID(), year: 2019, make: "Ford", model: "Mustang", trim: "GT")
        #expect(car.shortLabel == "2019 Mustang GT")
        #expect(car.fullLabel == "2019 Ford Mustang GT")
        let noTrim = Car(ownerID: UserID(), year: 1995, make: "Mazda", model: "MX-5 Miata")
        #expect(noTrim.shortLabel == "1995 MX-5 Miata" && noTrim.fullLabel == "1995 Mazda MX-5 Miata")
        let v = CatalogVariant(id: 1, modelID: 1, make: "Nissan", model: "350Z", year: 2005, trim: "Track")
        #expect(v.label == "2005 Nissan 350Z Track")
        #expect(SpecOverrides().isEmpty && !SpecOverrides(hp: 1).isEmpty)
    }

    @Test func postKinds() {
        let u = UserID()
        #expect(Post(authorID: u, videoPath: nil, photoPaths: ["a"], posterPath: "a", durationMs: 0).isPhotoPost)
        #expect(!Post(authorID: u, videoPath: "v", photoPaths: ["a"], posterPath: "a", durationMs: 1).isPhotoPost)
        #expect(!Post(authorID: u, videoPath: nil, posterPath: "a", durationMs: 0).isPhotoPost)
    }

    @Test func listingExpiry() {
        let now = Date.now
        func listing(_ status: ListingStatus, age: TimeInterval?) -> Listing {
            Listing(sellerID: UserID(), kind: .part, title: "x", priceCents: 1, condition: .used, region: "",
                    status: status, updatedAt: age.map { now.addingTimeInterval(-$0) })
        }
        #expect(!listing(.active, age: nil).isExpired(at: now))
        #expect(!listing(.active, age: Listing.expiresAfter).isExpired(at: now))
        #expect(listing(.active, age: Listing.expiresAfter + 1).isExpired(at: now))
        #expect(!listing(.sold, age: Listing.expiresAfter * 2).isExpired(at: now))
        #expect(Listing.expiresAfter == 90 * 86_400)
    }

    @Test func meetTiming() {
        let now = Date.now
        let m = Meet(hostID: UserID(), title: "x", kind: .meet, coordinate: .init(latitude: 0, longitude: 0), placeName: "",
                     startsAt: now, endsAt: now.addingTimeInterval(60))
        #expect(m.isHappening(at: now))
        #expect(!m.isHappening(at: now.addingTimeInterval(-1)))
        #expect(!m.isHappening(at: now.addingTimeInterval(60)))
        var cancelled = m
        cancelled.cancelledAt = now
        #expect(!cancelled.isHappening(at: now))
    }

    @Test func onTheWay() {
        let now = Date.now
        let meet = MeetID(), user = UserID()
        #expect(MeetRSVP(meetID: meet, userID: user, status: .going, onTheWayUntil: now.addingTimeInterval(1)).isOnTheWay(at: now))
        #expect(!MeetRSVP(meetID: meet, userID: user, status: .going, onTheWayUntil: now).isOnTheWay(at: now))
        #expect(!MeetRSVP(meetID: meet, userID: user, status: .maybe, onTheWayUntil: now.addingTimeInterval(9)).isOnTheWay(at: now))
        #expect(!MeetRSVP(meetID: meet, userID: user, status: .going).isOnTheWay(at: now))
    }

    @Test func reportLifetimes() {
        #expect(ReportKind.police.lifetime == 2700)
        #expect(ReportKind.hazard.lifetime == 7200)
        #expect(ReportKind.closure.lifetime == 86_400)
        #expect(ReportKind.pothole.lifetime == 7_776_000)
        #expect(ReportKind.roughRoad.lifetime == 7_776_000)
        for k in [ReportKind.speedBump, .steepEntrance, .fuelE85, .speedCamera, .redLightCamera] { #expect(k.lifetime == nil) }
        #expect(Set(ReportKind.allCases.filter(\.affectsClearance)) == [.speedBump, .steepEntrance, .pothole, .roughRoad])
    }

    @Test func muteEnds() {
        let now = Date.now
        #expect(MuteDuration.eightHours.end(from: now) == now.addingTimeInterval(8 * 3600))
        #expect(MuteDuration.week.end(from: now) == now.addingTimeInterval(7 * 86_400))
        #expect(MuteDuration.untilTurnedOn.end(from: now) == nil)
        #expect(Set(Reaction.allCases.map(\.glyph)).count == Reaction.allCases.count)
        #expect(Reaction(rawValue: "thumbs_up") == .thumbsUp)
    }

    @Test func termsAndGuideAndAuthorization() {
        var p = Profile(userID: UserID(), uid: 1, handle: "abc", displayName: "A")
        #expect(!p.acceptedCurrentTerms)
        p.acceptedTermsAt = Terms.effectiveAt
        #expect(p.acceptedCurrentTerms)
        let g = Guide(id: GuideID(), task: "t", make: "Honda", model: "S2000", difficulty: 1, timeMinMinutes: 1, timeMaxMinutes: 2)
        #expect(g.vehicleLabel == "Honda S2000")
        #expect(Guide(id: GuideID(), task: "t", make: "Honda", difficulty: 1, timeMinMinutes: 1, timeMaxMinutes: 2).vehicleLabel == "Honda")
        #expect(LocationAuthorization.whenInUse.allowsUse && LocationAuthorization.always.allowsUse)
        #expect(![LocationAuthorization.notDetermined, .denied, .restricted].contains { $0.allowsUse })
        #expect(ContentRef.user(p.userID) == ContentRef(kind: .user, id: p.userID.description))
        let h = HelpRequestID()
        #expect(ContentRef.help(h).kind == .help && ContentRef.help(h).id == h.description)
    }

    @Test func activityKindDecodesUnknownAsOther() throws {
        let kinds = try JSONDecoder().decode([ActivityKind].self, from: Data(#"["price_drop","brand_new_kind","like"]"#.utf8))
        #expect(kinds == [.priceDrop, .other, .like])
        let item = ActivityItem(kind: .like, title: "x")
        #expect(item.isUnread)
        #expect(!ActivityItem(kind: .like, title: "x", readAt: .now).isUnread)
    }

    @Test func snakeCaseRawValuesMatchTheDatabaseEnums() {
        #expect(ListingCategory.wheelsTires.rawValue == "wheels_tires")
        #expect(ListingCondition.forParts.rawValue == "for_parts")
        #expect(MeetKind.trackDay.rawValue == "track_day")
        #expect(Drivetrain.fourWD.rawValue == "4wd")
        #expect(Aspiration.twinCharged.rawValue == "twincharged")
        #expect(ContentReportReason.dangerousDriving.rawValue == "dangerous_driving")
        #expect(HelpKind.flatTire.rawValue == "flat_tire")
        #expect(ReportKind.fuelE85.rawValue == "fuel_e85")
    }

    @Test func teamPermissionsBits() {
        #expect(TeamPermissions.all.rawValue == 63)  // `teams_bootstrap` gives the owner 63
        #expect(TeamPermissions.all.contains([.kick, .hostMeets]))
        #expect(TeamPermissions.kick.rawValue == 8 && TeamPermissions.deleteMessages.rawValue == 16)
    }

    @Test func modelsRoundTripThroughJSON() throws {
        let car = Car(ownerID: UserID(), catalogVariantID: 7, year: 2020, make: "Toyota", model: "GR Supra", trim: "3.0",
                      specOverrides: SpecOverrides(hp: 382, drivetrain: .rwd, gears: [3.0, 2.0]), mods: ["catback"],
                      createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let message = Message(id: MessageID(raw: 3), target: .thread(ThreadID()), authorID: UserID(), body: "hi",
                              createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(try JSONDecoder().decode(Car.self, from: JSONEncoder().encode(car)) == car)
        #expect(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message)) == message)
        let perms = TeamPermissions([.kick, .manageRoles])
        #expect(try JSONDecoder().decode(TeamPermissions.self, from: JSONEncoder().encode(perms)) == perms)
    }

    @Test func appTabsAndMapGlyphs() {
        #expect(AppTab.allCases.sorted() == [.map, .feed, .market, .teams, .garage])
        #expect(AppTab.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
        #expect(MapGlyph.freeVehicles.count == 16 && Set(MapGlyph.freeVehicles).count == 16)
        #expect(MapGlyph.report(.speedBump).name == "report.speed_bump")
        #expect(MapGlyph.meet(.trackDay).name == "meet.track_day")
        let g: MapGlyph = "coupe"
        #expect(g == MapGlyph("coupe"))
        #expect(!AccountSuspension.message.isEmpty)
    }

    @Test func appConfigPaths() {
        #expect(AppConfig.lastDiagnosticPayloadURL.deletingLastPathComponent() == AppConfig.metricKitDirectory)
        #expect(AppConfig.lastMetricPayloadURL.lastPathComponent == "last-metrics.json")
        #expect(AppConfig.local.gatewayURL.absoluteString == "http://127.0.0.1:8080")
        #expect(AppConfig.local.linkHost == nil)
        #expect(AppConfig.siteHost == (Route.linkHost ?? "waypoints.app"))
    }
}
