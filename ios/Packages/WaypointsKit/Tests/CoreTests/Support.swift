import Foundation
@testable import Core

typealias Seed = PreviewSeed

/// A fresh store signed in as `user` (the seed's Maya by default), or signed out.
func makeStore(as user: UserID? = Seed.me) async -> PreviewStore {
    let store = PreviewStore(signedIn: false)
    if let user { await store.setSession(PreviewStore.makeSession(for: user, needsOnboarding: false)) }
    return store
}

extension PreviewStore {
    func signIn(as user: UserID) { setSession(PreviewStore.makeSession(for: user, needsOnboarding: false)) }
}

let here = Coordinate(latitude: 39.9405, longitude: -75.0094)

func meetDraft(title: String = "Sunday drive", visibility: MeetVisibility = .public, team: TeamID? = nil,
               capacity: Int? = nil, startsIn: TimeInterval = 3600) -> MeetDraft {
    MeetDraft(title: title, kind: .meet, coordinate: here, placeName: "Lot", startsAt: .now.addingTimeInterval(startsIn),
              endsAt: .now.addingTimeInterval(startsIn + 7200), visibility: visibility, teamID: team, capacity: capacity)
}

func photoPost(_ caption: String = "On the road", car: CarID? = nil, meet: MeetID? = nil) -> NewPost {
    NewPost(carID: car, meetID: meet, videoPath: nil, photoPaths: ["p/1.jpg"], posterPath: "p/1.jpg", caption: caption, durationMs: 0)
}

/// Seed lookups by position, as the seed arrays are ordered.
enum S {
    static let mustang = Seed.car(1), e46 = Seed.car(2), supra = Seed.car(3), civic = Seed.car(4), wrx = Seed.car(5)
    static let camaro = Seed.car(6), miata = Seed.car(9), typeR = Seed.car(12)
    static var jlcGeneral: ChannelID { Seed.channels[0].id }
    static var jlcGarage: ChannelID { Seed.channels[3].id }
    static var dvmGeneral: ChannelID { Seed.channels[8].id }
    static var dm: ThreadID { Seed.dmWithDevon.id }
    static var coffee: MeetID { Seed.meets[0].id }      // devon, public, upcoming
    static var cruise: MeetID { Seed.meets[1].id }      // rosa, SJS team meet
    static var hangout: MeetID { Seed.meets[2].id }     // jae, happening now
    static var classics: MeetID { Seed.meets[3].id }    // theo, show
    static var waterfront: MeetID { Seed.meets[5].id }  // marcus, capacity 4, waitlist nina, maya, sam
}
