import Foundation

extension PreviewStore: GarageRepository {
    /// `car_owner(car) = auth.uid()`: the write policies on cars, photos, and timelines.
    func requireOwnCar(_ id: CarID) throws {
        guard let car = cars[id] else { throw WaypointsError.notFound }
        guard car.ownerID == (try me()) else { throw WaypointsError.forbidden }
    }
    /// `can_read_car`.
    func carReadable(_ id: CarID) -> Bool { cars[id].map { profileReadable($0.ownerID) } ?? false }

    public func cars(of owner: UserID) async throws -> [Car] {
        guard profileReadable(owner) else { return [] }
        return carList(of: owner)
    }
    public func car(_ id: CarID) async throws -> Car {
        guard let car = cars[id], profileReadable(car.ownerID) else { throw WaypointsError.notFound }
        return car
    }
    public func createCar(_ new: NewCar) async throws -> Car {
        let me = try me()
        try check((1...40).contains(new.make.count), "make")
        try check((1...60).contains(new.model.count), "model")
        try check((new.nickname ?? "").count <= 30, "nickname")
        let car = Car(ownerID: me, catalogVariantID: new.catalogVariantID, year: new.year, make: new.make,
                      model: new.model, trim: new.trim, nickname: new.nickname, colorFamily: new.colorFamily,
                      colorHex: new.colorHex, paintName: new.paintName, clearance: new.clearance,
                      sort: carList(of: me).count)
        cars[car.id] = car
        if var profile = profiles[me], profile.primaryCarID == nil {
            profile.primaryCarID = car.id
            profileChanged(profile)
        }
        carsChanged(of: me)
        return car
    }
    public func updateCar(_ car: Car) async throws -> Car {
        try requireOwnCar(car.id)
        try check((1...40).contains(car.make.count), "make")
        try check((1...60).contains(car.model.count), "model")
        try check((car.nickname ?? "").count <= 30, "nickname")
        guard car.ownerID == cars[car.id]?.ownerID else { throw WaypointsError.forbidden }
        cars[car.id] = car
        carsChanged(of: car.ownerID)
        return car
    }
    /// Cascades like the foreign keys: photos, timeline, costs, builds, Showdown entry; a
    /// listing and a primary-car pointer are cleared.
    public func deleteCar(_ id: CarID) async throws {
        try requireOwnCar(id)
        let me = try me()
        cars[id] = nil
        carPhotos.removeAll { $0.carID == id }
        let entries = Set(buildEntries.filter { $0.carID == id }.map(\.id))
        buildEntries.removeAll { $0.carID == id }
        buildCosts = buildCosts.filter { !entries.contains($0.key) }
        savedBuilds[id] = nil
        showdown[id] = nil
        for (key, listing) in listings where listing.carID == id { listings[key]?.carID = nil }
        if var profile = profiles[me], profile.primaryCarID == id {
            profile.primaryCarID = carList(of: me).first?.id
            profileChanged(profile)
        }
        carsChanged(of: me)
    }
    public func paintNames(forMake make: String) async throws -> [String] {
        Array(Set(cars.values.filter { $0.make.caseInsensitiveCompare(make) == .orderedSame && profileReadable($0.ownerID) }
            .compactMap(\.paintName))).sorted()
    }
    public func reorderCars(_ ids: [CarID]) async throws {
        let me = try me()
        for (index, id) in ids.enumerated() where cars[id]?.ownerID == me { cars[id]?.sort = index }
        carsChanged(of: me)
    }

    public func photos(of car: CarID) async throws -> [CarPhoto] {
        guard carReadable(car) else { return [] }
        return carPhotos.filter { $0.carID == car }.sorted { $0.sort < $1.sort }
    }
    public func addPhoto(to car: CarID, media: StoredMedia) async throws -> CarPhoto {
        try requireOwnCar(car)
        let photo = CarPhoto(carID: car, path: media.path, width: media.width ?? 0, height: media.height ?? 0,
                             sort: carPhotos.filter { $0.carID == car }.count)
        carPhotos.append(photo)
        return photo
    }
    public func removePhoto(_ id: CarPhotoID) async throws {
        guard let photo = carPhotos.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        try requireOwnCar(photo.carID)
        carPhotos.removeAll { $0.id == id }
    }
    public func reorderPhotos(of car: CarID, _ ids: [CarPhotoID]) async throws {
        try requireOwnCar(car)
        for (index, id) in ids.enumerated() {
            if let i = carPhotos.firstIndex(where: { $0.id == id && $0.carID == car }) { carPhotos[i].sort = index }
        }
    }

    /// GAR-19: planned entries are the owner's alone (`build_entries_read`).
    public func buildEntries(of car: CarID) async throws -> [BuildEntry] {
        guard carReadable(car) else { return [] }
        let mine = cars[car]?.ownerID == session?.userID
        return buildEntries.filter { $0.carID == car && (!$0.isPlanned || mine) }
            .sorted { $0.happenedOn > $1.happenedOn }
    }
    func checkEntry(_ entry: BuildEntry) throws {
        try check((1...60).contains(entry.title.count), "title")
        try check(entry.body.count <= 500, "body")
    }
    public func addBuildEntry(_ entry: BuildEntry) async throws -> BuildEntry {
        try requireOwnCar(entry.carID)
        try checkEntry(entry)
        guard !buildEntries.contains(where: { $0.id == entry.id }) else { throw WaypointsError.conflict("id") }
        buildEntries.append(entry)
        return entry
    }
    public func updateBuildEntry(_ entry: BuildEntry) async throws -> BuildEntry {
        guard let i = buildEntries.firstIndex(where: { $0.id == entry.id }) else { throw WaypointsError.notFound }
        try requireOwnCar(buildEntries[i].carID)
        try requireOwnCar(entry.carID)
        try checkEntry(entry)
        buildEntries[i] = entry
        return entry
    }
    public func deleteBuildEntry(_ id: BuildEntryID) async throws {
        guard let entry = buildEntries.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        try requireOwnCar(entry.carID)
        buildEntries.removeAll { $0.id == id }
        buildCosts[id] = nil
    }

    public func savedBuilds(for car: CarID) async throws -> [SavedBuild] {
        guard carReadable(car) else { throw WaypointsError.notFound }
        return savedBuilds[car] ?? []
    }
    /// The `cars.saved_builds` check: at most `SavedBuild.limit`.
    public func setSavedBuilds(_ builds: [SavedBuild], for car: CarID) async throws {
        try requireOwnCar(car)
        try check(builds.count <= SavedBuild.limit, "saved_builds")
        try check(builds.allSatisfy { $0.name.count <= SavedBuild.nameLimit }, "saved_builds")
        savedBuilds[car] = builds
    }

    /// GAR-18 `build_costs(car)`: the owner's alone; empty for anyone else.
    public func buildCosts(of car: CarID) async throws -> [BuildEntryID: Int] {
        guard let me = session?.userID, cars[car]?.ownerID == me else { return [:] }
        let ids = Set(buildEntries.filter { $0.carID == car }.map(\.id))
        return buildCosts.filter { ids.contains($0.key) }
    }
    public func setBuildCost(_ id: BuildEntryID, cents: Int?) async throws {
        guard let entry = buildEntries.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        try requireOwnCar(entry.carID)
        try check((cents ?? 0) >= 0, "cost_cents")
        buildCosts[id] = cents
    }

    public func carChanges(of owner: UserID) async -> AsyncStream<[Car]> {
        carBroadcasts[owner, default: Broadcast()].subscribe(initial: carList(of: owner))
    }
}

extension PreviewStore: MediaStore {
    public func upload(_ data: Data, contentType: String, to bucket: MediaBucket,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> StoredMedia {
        let me = try me()
        guard bucket != .catalog else { throw WaypointsError.forbidden }
        for step in 1...4 {
            try await Task.sleep(for: .milliseconds(150))
            progress(Double(step) / 4)
        }
        let ext = contentType.split(separator: "/").last.map(String.init) ?? "bin"
        let path = "\(me)/\(UUID().uuidString.lowercased()).\(ext)"
        PreviewMedia.store(data, bucket: bucket, path: path)
        return StoredMedia(bucket: bucket, path: path)
    }
    public func delete(_ media: StoredMedia) async throws {
        guard media.path.hasPrefix("\(try me())/") else { throw WaypointsError.forbidden }
        try? FileManager.default.removeItem(at: PreviewMedia.fileURL(bucket: media.bucket, path: media.path))
    }
    public nonisolated func publicURL(bucket: MediaBucket, path: String) -> URL {
        PreviewMedia.url(bucket: bucket, path: path)
    }
    public nonisolated func signedURL(bucket: MediaBucket, path: String) async throws -> URL {
        PreviewMedia.url(bucket: bucket, path: path)
    }
}

extension PreviewStore: SpotRepository {
    public func spots(by spotter: UserID) async throws -> [Spot] {
        guard visible(spotter) else { return [] }
        return spots.filter { $0.spotterID == spotter }.sorted { $0.createdAt > $1.createdAt }
    }
    /// Like `LiveSpots`, the spotter is always the caller.
    public func addSpot(_ spot: Spot) async throws -> Spot {
        let me = try me()
        try check((1...40).contains(spot.make.count), "make")
        try check((1...60).contains(spot.model.count), "model")
        let row = Spot(id: spot.id, spotterID: me, catalogModelID: spot.catalogModelID, year: spot.year, make: spot.make,
                       model: spot.model, photoPath: spot.photoPath, city: spot.city, createdAt: spot.createdAt)
        spots.append(row)
        return row
    }
    public func deleteSpot(_ id: SpotID) async throws {
        guard let spot = spots.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        guard spot.spotterID == (try me()) else { throw WaypointsError.forbidden }
        spots.removeAll { $0.id == id }
    }
}

extension PreviewStore: ProgressRepository {
    public func achievements(of user: UserID) async throws -> [Achievement] {
        achievements.filter { $0.userID == user }
    }
    public func myProgress() async throws -> [AchievementProgress] {
        let me = try me()
        let earned = Dictionary(achievements.filter { $0.userID == me }.map { ($0.key, $0.earnedAt) }) { a, _ in a }
        let confirmed = reports.values.filter { $0.authorID == me && $0.confirmations > 1 }.count
        let distinctSpots = Set(spots.filter { $0.spotterID == me }.map(\.catalogModelID)).count
        let rated = roadRatings.keys.filter { $0.b == me.raw }.count
        let myCars = carList(of: me).map(\.id)
        let longestBuild = myCars.map { car in buildEntries.filter { $0.carID == car }.count }.max() ?? 0
        let guideLogged = buildEntries.contains { myCars.contains($0.carID) && $0.body.hasPrefix("Waypoints guide · ") } ? 1 : 0
        let loopsSaved = roadLoops.values.filter { $0.ownerID == me }.count
        let targets: [(String, Int, Int)] = [
            ("first_meet", earned["first_meet"] == nil ? 0 : 1, 1),
            ("host_3", 0, 3),
            ("reports_10", confirmed, 10),
            ("reports_50", confirmed, 50),
            ("spots_25", distinctSpots, 25),
            ("spots_100", distinctSpots, 100),
            ("roads_5", rated, 5),
            ("build_10", longestBuild, 10),
            ("showdown_top10", 0, 1),
            ("convoy_lead", 0, 1),
            ("strip_12s", 0, 1),
            ("strip_10s", 0, 1),
            ("spots_10", distinctSpots, 10),
            ("loop_saved", loopsSaved, 1),
            ("guide_logged", guideLogged, 1),
        ]
        return targets.map { AchievementProgress(key: $0.0, current: min($0.1, $0.2), target: $0.2, earnedAt: earned[$0.0]) }
    }
    /// `race_results_insert_own`: your own run in your own car.
    public func saveRaceResult(_ result: RaceResult) async throws -> RaceResult {
        guard result.userID == (try me()) else { throw WaypointsError.forbidden }
        try requireOwnCar(result.carID)
        raceResults.append(result)
        return result
    }
    public func raceResults(for car: CarID) async throws -> [RaceResult] {
        raceResults.filter { $0.carID == car }.sorted { $0.etMs < $1.etMs }
    }
    public func raceResults(by user: UserID, limit: Int) async throws -> [RaceResult] {
        Array(raceResults.filter { $0.userID == user }.sorted { $0.etMs < $1.etMs }.prefix(limit))
    }
    public func bestRaceResults(limit: Int) async throws -> [RaceResult] {
        Array(raceResults.sorted { $0.etMs < $1.etMs }.prefix(limit))
    }

    public func carOfWeek() async throws -> CarOfWeekPick { _ = try me(); return PreviewSeed.carOfWeek }
    public func saveCarOfWeekRun(etMs: Int, trapMphX10: Int, reactionMs: Int, modelVersion: Int) async throws {
        let me = try me()
        try check((4000...60000).contains(etMs), "etMs")
        weeklyRuns.append(WeeklyRun(userID: me, displayName: profiles[me]?.displayName ?? "", etMs: etMs,
                                    trapMphX10: trapMphX10, reactionMs: reactionMs, modelVersion: modelVersion,
                                    createdAt: .now))
    }
    /// `car_of_week_board`: best run each for the caller, friends, and teammates.
    public func carOfWeekRuns() async throws -> [WeeklyRun] {
        let me = try me()
        var best: [UserID: WeeklyRun] = [:]
        for r in weeklyRuns where (best[r.userID]?.etMs ?? Int.max) > r.etMs { best[r.userID] = r }
        let myTeams = Set(members.filter { $0.userID == me }.map(\.teamID))
        let mates = Set(members.filter { myTeams.contains($0.teamID) }.map(\.userID))
        return best.values
            .filter { $0.userID == me || (!isBlockedEitherWay(me, $0.userID) && (areFriends(me, $0.userID) || mates.contains($0.userID))) }
            .sorted { $0.etMs < $1.etMs }
            .prefix(100).map { $0 }
    }
}
