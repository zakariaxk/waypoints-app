import Core
import DesignSystem
import MapKit
import SwiftUI
import UserNotifications

// MARK: MEET-6 reminders

/// The local "starts in 30 minutes" reminder for a meet you're Going to. Scheduled on the
/// device; no server job. The answer to "Remind you before it starts?" is kept per meet so
/// Going asks it once.
enum MeetReminder {
    static let lead: TimeInterval = 30 * 60

    private static func key(_ id: MeetID) -> String { "meet.remind.\(id)" }
    private static func identifier(_ id: MeetID) -> String { "meet.reminder.\(id)" }

    /// nil until the person has answered for this meet.
    static func answer(for id: MeetID) -> Bool? { UserDefaults.standard.object(forKey: key(id)) as? Bool }
    static func setAnswer(_ yes: Bool, for id: MeetID) { UserDefaults.standard.set(yes, forKey: key(id)) }

    /// Brings the pending reminder in line with the meet and the RSVP: scheduled (or moved to a
    /// new start time) while Going with a yes, removed otherwise.
    static func sync(_ meet: Meet, going: Bool) async {
        if going, meet.cancelledAt == nil, answer(for: meet.id) == true {
            await schedule(meet)
        } else {
            cancel(meet.id)
        }
    }

    static func cancel(_ id: MeetID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier(id)])
    }

    /// The first yes is a notification permission moment (plan 10.2, ACC-7): asked even when the
    /// meet is too close for this reminder, so the first Going RSVP is where it happens.
    private static func schedule(_ meet: Meet) async {
        let fireAt = meet.startsAt.addingTimeInterval(-lead)
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            UserDefaults.standard.set(true, forKey: "notifications.asked")
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        case .denied:
            return
        default:
            break
        }
        guard fireAt > .now else { cancel(meet.id); return }
        let content = UNMutableNotificationContent()
        content.title = meet.title
        content.body = meet.placeName.isEmpty
            ? String(localized: "Starts in 30 minutes.", bundle: .module)
            : String(localized: "Starts in 30 minutes at \(meet.placeName).", bundle: .module)
        content.sound = .default
        content.userInfo = ["url": "waypoints://meet/\(meet.id)"]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireAt)
        let request = UNNotificationRequest(identifier: identifier(meet.id), content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        try? await center.add(request)
    }
}

/// E2 "Going": which car, and whether to be reminded, asked once in one sheet (MEET-4).
struct GoingSheet: View {
    let cars: [Car]
    let askCar: Bool
    let askRemind: Bool
    let onGo: (_ car: CarID?, _ remind: Bool?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var car: CarID?
    @State private var remind = true

    init(cars: [Car], askCar: Bool, askRemind: Bool, onGo: @escaping (CarID?, Bool?) -> Void) {
        self.cars = cars; self.askCar = askCar; self.askRemind = askRemind; self.onGo = onGo
        _car = State(initialValue: cars.first?.id)
    }

    var body: some View {
        Sheet(Text("Going", bundle: .module)) {
            VStack(alignment: .leading, spacing: Space.s16) {
                if askCar {
                    Text("Which car are you bringing?", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    VStack(spacing: 0) {
                        ForEach(cars) { c in
                            Button { car = c.id } label: {
                                Row(Text(verbatim: c.shortLabel), trailing: {
                                    if car == c.id { Image(systemName: "checkmark").foregroundStyle(Color.sodium).accessibilityHidden(true) }
                                })
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityAddTraits(car == c.id ? .isSelected : [])
                        }
                        Button { car = nil } label: {
                            Row(Text("Not sure yet", bundle: .module), showsDivider: false, trailing: {
                                if car == nil { Image(systemName: "checkmark").foregroundStyle(Color.sodium).accessibilityHidden(true) }
                            })
                        }
                        .accessibilityAddTraits(car == nil ? .isSelected : [])
                        .buttonStyle(RowButtonStyle())
                    }
                    .padding(.horizontal, -Space.margin)
                }
                if askRemind {
                    Row(Text("Remind you before it starts?", bundle: .module), subtitle: Text("30 minutes before", bundle: .module), showsDivider: false, trailing: {
                        Toggle("", isOn: $remind).labelsHidden().tint(.sodium)
                    })
                    .padding(.horizontal, -Space.margin)
                }
                PrimaryButton("I'm going") {
                    onGo(askCar ? car : cars.first?.id, askRemind ? remind : nil)
                    dismiss()
                }
            }
            .padding(Space.margin)
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: MEET-12 recurrence copy

extension MeetFormat {
    static func recurrenceTitle(_ r: MeetRecurrence?) -> LocalizedStringKey {
        switch r {
        case nil: "Doesn't repeat"
        case .weekly: "Weekly"
        case .biweekly: "Every two weeks"
        case .monthly: "Monthly"
        }
    }

    /// "Every Saturday", "Every other Saturday", "First Saturday of the month".
    static func repeats(_ m: Meet) -> String? {
        guard let r = m.recurrence else { return nil }
        let day = m.startsAt.formatted(.dateTime.weekday(.wide))
        switch r {
        case .weekly: return String(localized: "Every \(day)", bundle: .module)
        case .biweekly: return String(localized: "Every other \(day)", bundle: .module)
        case .monthly:
            let nth = (Calendar.current.component(.day, from: m.startsAt) - 1) / 7
            let ordinal = [String(localized: "First", bundle: .module), String(localized: "Second", bundle: .module), String(localized: "Third", bundle: .module),
                           String(localized: "Fourth", bundle: .module), String(localized: "Last", bundle: .module)][min(nth, 4)]
            return String(localized: "\(ordinal) \(day) of the month", bundle: .module)
        }
    }
}

// MARK: LINK-5 share card

/// A meet as an image: map snapshot with the pin, title, time, and place.
struct MeetShareCard: View {
    let meet: Meet
    let map: UIImage?

    static let width = Size.row * 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let map {
                    Image(uiImage: map).resizable().scaledToFill()
                } else {
                    Color.concrete
                }
                MeetPin(kind: meet.kind.rawValue).frame(width: Size.Marker.meetPin, height: Size.Marker.meetPin)
            }
            .frame(width: Self.width, height: Size.row * 3)
            .clipped()
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(MeetFormat.kindTitle(meet.kind), bundle: .module).typeStyle(.label).foregroundStyle(Color.sodium)
                Text(verbatim: meet.title).typeStyle(.title).foregroundStyle(Color.chalk)
                Text(readout: meet.startsAt.formatted(.dateTime.weekday(.wide).month().day().hour().minute()), token: .readoutM)
                    .foregroundStyle(Color.chalk)
                if !meet.placeName.isEmpty {
                    Text(verbatim: meet.placeName).typeStyle(.sub).foregroundStyle(Color.dust)
                }
                if let r = MeetFormat.repeats(meet) {
                    Text(verbatim: r).typeStyle(.sub).foregroundStyle(Color.dust)
                }
                Text("Waypoints", bundle: .module).typeStyle(.label).foregroundStyle(Color.gravel).padding(.top, Space.s8)
            }
            .padding(Space.s16)
            .frame(width: Self.width, alignment: .leading)
        }
        .background(Color.tarmac)
        .clipShape(RoundedRectangle(cornerRadius: Radius.r20))
        .environment(\.colorScheme, .dark)
    }

    /// Renders the card with a fresh dark map snapshot around the meet.
    @MainActor
    static func render(_ meet: Meet, scale: CGFloat) async -> UIImage? {
        let map = await snapshot(meet.coordinate, size: CGSize(width: width, height: Size.row * 3))
        let renderer = ImageRenderer(content: MeetShareCard(meet: meet, map: map))
        renderer.scale = scale
        return renderer.uiImage
    }

    /// Nonisolated: the snapshot isn't Sendable, so it stays off the main actor; only the image crosses.
    nonisolated private static func snapshot(_ c: Coordinate, size: CGSize) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude),
                                            latitudinalMeters: 1200, longitudinalMeters: 1200)
        options.size = size
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        options.pointOfInterestFilter = .excludingAll
        return try? await MKMapSnapshotter(options: options).start().image
    }
}

// MARK: FEED-11 posts from this meet

/// E2's "Posts" strip: posts tagged with the meet, newest first. Hidden when there are none.
struct MeetPostsStrip: View {
    let env: AppEnvironment
    let meetID: MeetID
    @State private var posts: [Post] = []

    var body: some View {
        Group {
            if !posts.isEmpty {
                VStack(alignment: .leading, spacing: Space.s8) {
                    Text("Posts", bundle: .module).typeStyle(.label).foregroundStyle(Color.dust)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.s8) {
                            ForEach(posts) { p in
                                Button { env.router.open(.post(p.id)) } label: {
                                    MediaView(url: env.media.publicURL(bucket: .posts, path: p.posterPath), aspectRatio: 9.0 / 16.0,
                                              cornerRadius: Radius.r12, label: Text(verbatim: p.caption))
                                        .frame(width: Size.row * 1.5, height: Size.row * 2.67)
                                }
                                .buttonStyle(PressScaleStyle())
                            }
                        }
                    }
                }
            }
        }
        .task(id: meetID) {
            // SAFE-3: posts and authors the user reported stay hidden for them.
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            posts = ((try? await env.posts.postsFromMeet(meetID)) ?? []).filter {
                !hidden.contains(ContentRef(kind: .post, id: $0.id.description))
                    && !hidden.contains(ContentRef(kind: .user, id: $0.authorID.description))
            }
        }
    }
}

// MARK: SET-3 distances, MEET-14 eligibility

extension MeetFormat {
    /// A distance in the locale's road units ("2.3 mi", "3.7 km").
    static func distance(_ meters: Double) -> String {
        Measurement(value: meters, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    /// The place name with how far it is from you, when both are known.
    static func place(_ m: Meet, from here: Coordinate?) -> String {
        guard let here else { return m.placeName }
        let away = distance(here.distance(to: m.coordinate))
        return m.placeName.isEmpty ? away : "\(m.placeName) · \(away)"
    }

    /// People's choice runs at meets and shows (MEET-14).
    static func hasChoice(_ m: Meet) -> Bool { m.kind == .meet || m.kind == .show }

    /// "2nd" in the locale's form: a place in the waitlist (MEET-15).
    static func ordinal(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .ordinal
        return f.string(from: n as NSNumber) ?? "\(n)"
    }
}

// MARK: MEET-7 venue notes

extension MeetFormat {
    /// "Flat entrance · Medium lot · Lit at night".
    static func venue(_ n: VenueNote) -> String {
        let entrance = switch n.entrance {
        case .flat: String(localized: "Flat entrance", bundle: .module)
        case .moderate: String(localized: "Moderate entrance", bundle: .module)
        case .steep: String(localized: "Steep entrance", bundle: .module)
        }
        let lot = switch n.lotSize {
        case .small: String(localized: "Small lot", bundle: .module)
        case .medium: String(localized: "Medium lot", bundle: .module)
        case .large: String(localized: "Large lot", bundle: .module)
        }
        let lit = n.lit ? String(localized: "Lit at night", bundle: .module) : String(localized: "Not lit", bundle: .module)
        return [entrance, lot, lit].joined(separator: " · ")
    }
}

// MARK: MEET-13, MEET-15 rules

extension MeetFormat {
    /// MEET-15: the waitlist in line order, earliest first.
    static func waitlist(_ rsvps: [MeetRSVP]) -> [MeetRSVP] {
        rsvps.filter { $0.status == .waitlist }.sorted { $0.waitlistedAt ?? .distantPast < $1.waitlistedAt ?? .distantPast }
    }

    /// MEET-13: the host of a live-or-imminent cruise with a destination or a saved road may
    /// Roll out, from 15 minutes before the start until it ends.
    static func canRollOut(_ m: Meet, me: UserID?, hasRoad: Bool, now: Date = .now) -> Bool {
        m.hostID == me && m.kind == .cruise && m.cancelledAt == nil && (m.destination != nil || hasRoad)
            && m.startsAt.addingTimeInterval(-MeetReminder.lead / 2) <= now && now < m.endsAt
    }
}

// MARK: SOC-10 friends going

extension MeetFormat {
    /// The list row's line: "1 friend going", "3 friends going".
    static func friendsGoing(_ count: Int) -> String {
        count == 1 ? String(localized: "1 friend going", bundle: .module)
                   : String(localized: "\(count) friends going", bundle: .module)
    }

    /// E2's names under "Who's going": "Omar is going", "Omar and Priya are going",
    /// "Omar, Priya, Sam and 2 more going" — up to three names.
    static func friendsGoing(_ friends: [Friend]) -> String {
        let names = friends.prefix(3).map(\.profile.displayName)
        let more = friends.count - names.count
        switch (names.count, more) {
        case (1, 0): return String(localized: "\(names[0]) is going", bundle: .module)
        case (2, 0): return String(localized: "\(names[0]) and \(names[1]) are going", bundle: .module)
        case (3, 0): return String(localized: "\(names[0]), \(names[1]) and \(names[2]) are going", bundle: .module)
        default:
            let list = names.joined(separator: ", ")
            return String(localized: "\(list) and \(more) more going", bundle: .module)
        }
    }
}

// MARK: MEET-13 road route

/// Google encoded polyline, precision 5: the convoy route format (`ConvoyState.routePolyline`).
enum Polyline {
    static func encode(_ path: [Coordinate]) -> String {
        var out = ""
        var lastLat = 0, lastLng = 0
        for c in path {
            let lat = Int((c.latitude * 1e5).rounded()), lng = Int((c.longitude * 1e5).rounded())
            append(lat - lastLat, to: &out)
            append(lng - lastLng, to: &out)
            lastLat = lat; lastLng = lng
        }
        return out
    }

    private static func append(_ delta: Int, to out: inout String) {
        var v = delta < 0 ? ~(delta << 1) : delta << 1
        while v >= 0x20 {
            out.unicodeScalars.append(Unicode.Scalar(UInt8((0x20 | (v & 0x1f)) + 63)))
            v >>= 5
        }
        out.unicodeScalars.append(Unicode.Scalar(UInt8(v + 63)))
    }
}

// MARK: MEET-17 discussion

/// The meet's comment thread (`meet_comments`): anyone who can see the meet can
/// post; the author and the meet host can delete, others can report or block.
struct MeetDiscussion: View {
    let env: AppEnvironment
    let meet: Meet
    @State private var comments: [MeetComment] = []
    @State private var authors: [UserID: Profile] = [:]
    @State private var draft = ""
    @State private var me: UserID?
    @State private var problem: String?
    @State private var loaded = false
    @State private var loadFailed = false
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            SectionLabel("DISCUSSION")
            if !loaded {
                SkeletonRow()
            } else if loadFailed {
                Text("Couldn't load comments. Check your connection and try again.", bundle: .module)
                    .typeStyle(.foot).foregroundStyle(Color.brake)
            } else if comments.isEmpty {
                Text("No comments yet.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust)
            }
            ForEach(comments) { c in commentRow(c) }
            if let problem {
                Text(verbatim: problem).typeStyle(.foot).foregroundStyle(Color.brake)
            }
            HStack(alignment: .bottom, spacing: Space.s8) {
                Field("Comment", text: $draft, prompt: "Add a comment", limit: 300)
                IconButton(Symbol.send, label: "Send") {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !sending, !text.isEmpty else { return }
                    sending = true
                    Task {
                        defer { sending = false }
                        if case .blocked = await env.safety.check(text) {
                            problem = String(localized: "That comment can't be posted.", bundle: .module)
                            return
                        }
                        do {
                            _ = try await env.meets.addComment(text, to: meet.id)
                            draft = ""
                            problem = nil
                        } catch WaypointsError.rateLimited {
                            problem = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module)
                        } catch {
                            problem = String(localized: "Couldn't post that comment. Try again.", bundle: .module)
                        }
                        await load()
                    }
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                .padding(.bottom, Space.s4)
            }
        }
        .task { me = await env.auth.currentSession()?.userID; await load() }
    }

    private func load() async {
        let list = try? await env.meets.comments(on: meet.id)
        // A failed reload keeps the comments already shown.
        loadFailed = list == nil && comments.isEmpty
        if let list {
            // SAFE-3: comments and authors the user reported stay hidden for them.
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            comments = list.filter {
                !hidden.contains(ContentRef(kind: .comment, id: $0.id.description))
                    && !hidden.contains(ContentRef(kind: .user, id: $0.authorID.description))
            }
        }
        loaded = true
        for p in (try? await env.profiles.profiles(Array(Set(comments.map(\.authorID))))) ?? [] { authors[p.userID] = p }
    }

    @ViewBuilder
    private func commentRow(_ c: MeetComment) -> some View {
        let a = authors[c.authorID]
        Row(Text(verbatim: "@\(a?.handle ?? "")  ") + Text(verbatim: c.body).fontWeight(.regular),
            subtitle: Text(verbatim: c.createdAt.formatted(.relative(presentation: .numeric))),
            leading: { Avatar(name: a?.displayName ?? "", url: a?.avatarPath.map { env.media.publicURL(bucket: .avatars, path: $0) }, size: .s28) })
            .contextMenu {
                if c.authorID != me {
                    Button(String(localized: "Report", bundle: .module)) { env.router.open(.reportContent(ContentRef(kind: .comment, id: c.id.description))) }
                    Button(String(localized: "Block", bundle: .module), role: .destructive) {
                        Task {
                            do {
                                try await env.safety.block(c.authorID)
                                comments.removeAll { $0.authorID == c.authorID }
                            } catch {
                                problem = String(localized: "Couldn't block them. Check your connection and try again.", bundle: .module)
                            }
                        }
                    }
                }
                if c.authorID == me || meet.hostID == me {
                    Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                        Task {
                            do {
                                try await env.meets.deleteMeetComment(c.id)
                                comments.removeAll { $0.id == c.id }
                                problem = nil
                            } catch {
                                problem = String(localized: "Couldn't delete that comment. Try again.", bundle: .module)
                            }
                        }
                    }
                }
            }
    }
}
