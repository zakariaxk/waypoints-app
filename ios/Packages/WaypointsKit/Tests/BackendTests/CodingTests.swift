import Core
import Foundation
import Testing
@testable import Backend

@Suite struct PostgresDateTests {
    static let reference = Date(timeIntervalSince1970: 1_794_249_000) // 2026-11-09T18:30:00Z

    @Test(arguments: [
        "2026-11-09T18:30:00Z",
        "2026-11-09T18:30:00+00:00",
        "2026-11-09T18:30:00+00",
        "2026-11-09T18:30:00+0000",
        "2026-11-09 18:30:00+00",
        "2026-11-09T13:30:00-05:00",
        "2026-11-09T13:30:00-05",
        "2026-11-10T00:00:00+05:30",
    ])
    func wholeSeconds(_ raw: String) {
        #expect(PostgresDate.parse(raw) == Self.reference)
    }

    @Test(arguments: [
        ("2026-11-09T18:30:00.123456+00:00", 0.123),
        ("2026-11-09T18:30:00.1+00:00", 0.1),
        ("2026-11-09T18:30:00.12Z", 0.12),
        ("2026-11-09 18:30:00.999999+00", 0.999),
    ])
    func fractionsKeepMilliseconds(_ raw: String, _ fraction: Double) throws {
        let date = try #require(PostgresDate.parse(raw))
        #expect(abs(date.timeIntervalSince(Self.reference) - fraction) < 0.0005)
    }

    @Test func bareDateIsLocalMidnight() throws {
        let date = try #require(PostgresDate.parse("2026-03-14"))
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect(c.year == 2026 && c.month == 3 && c.day == 14 && c.hour == 0 && c.minute == 0)
        #expect(PostgresDate.day(date) == "2026-03-14")
    }

    @Test(arguments: ["", "yesterday", "2026-1x-09", "not-a-date-at-all"])
    func garbageIsNil(_ raw: String) {
        #expect(PostgresDate.parse(raw) == nil)
    }

    @Test func timestampRoundTrips() {
        let date = Date(timeIntervalSince1970: 1_794_249_000.25)
        let text = PostgresDate.timestamp(date)
        #expect(text == "2026-11-09T18:30:00.250Z")
        #expect(PostgresDate.parse(text) == date)
    }

    @Test func dayPadsComponents() {
        let date = Calendar.current.date(from: DateComponents(year: 987, month: 1, day: 2))!
        #expect(PostgresDate.day(date) == "0987-01-02")
    }

    @Test func decoderRejectsBadDates() {
        struct Row: Decodable { let createdAt: Date }
        #expect(throws: DecodingError.self) { let _: Row = try decode(#"{"created_at":"soon"}"#) }
        #expect(throws: DecodingError.self) { let _: Row = try decode(#"{"created_at":12}"#) }
    }

    @Test func encoderWritesSnakeCaseAndTimestamps() throws {
        struct Body: Encodable { let acceptedTermsAt: Date; let primaryCarID: UUID }
        let object = try encodeObject(Body(acceptedTermsAt: Self.reference, primaryCarID: UUID(uuidString: uA)!))
        #expect(object["accepted_terms_at"] as? String == "2026-11-09T18:30:00.000Z")
        #expect((object["primary_car_id"] as? String)?.lowercased() == uA)
    }
}

@Suite struct WriteBodyTests {
    @Test func nullableEncodesNull() throws {
        struct Body: Encodable { let a: Nullable<Int>; let b: Nullable<String>; let c: Int? }
        let data = try Coders.encoder().encode(Body(a: .init(nil), b: .init("x"), c: nil))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""a":null"#))
        #expect(text.contains(#""b":"x""#))
        #expect(!text.contains(#""c""#)) // plain optionals are omitted: "leave unchanged"
    }

    @Test func profileUpdateUsesColumnNames() throws {
        // ProfileUpdate is Core's type, sent as is: its keys must land on profiles columns.
        let car = CarID()
        let object = try encodeObject(ProfileUpdate(displayName: "M", homeRegion: "NJ", markerTrail: "smoke",
                                                    primaryCarID: car, birthYear: 1990))
        #expect(Set(object.keys) == ["display_name", "home_region", "marker_trail", "primary_car_id", "birth_year"])
        #expect((object["primary_car_id"] as? String)?.lowercased() == car.key)
    }

    @Test func newCarSendsClearableColumns() throws {
        let owner = UserID()
        let car = NewCar(catalogVariantID: nil, year: 2004, make: "Honda", model: "S2000", trim: nil, nickname: "Silver",
                         colorFamily: nil, colorHex: nil, paintName: nil, clearance: .stock)
        let object = try encodeObject(CarWrite(car, owner: owner, sort: 2))
        #expect((object["owner_id"] as? String)?.lowercased() == owner.key)
        #expect(object["catalog_variant_id"] is NSNull && object["trim"] is NSNull && object["paint_name"] is NSNull)
        #expect(object["nickname"] as? String == "Silver" && object["sort"] as? Int == 2)
        // spec_overrides and mods fall to their column defaults on insert.
        #expect(object["spec_overrides"] == nil && object["mods"] == nil)
    }

    @Test func carUpdateNeverMovesOwner() throws {
        var specs = SpecOverrides()
        specs.hp = 300
        specs.torqueLbFt = 250
        let car = Car(id: CarID(), ownerID: UserID(), catalogVariantID: 7, year: 2020, make: "Toyota", model: "Supra",
                      trim: nil, nickname: nil, colorFamily: nil, colorHex: "#FFFFFF", paintName: nil, clearance: .slammed,
                      specOverrides: specs, mods: ["tune"], sort: 1, createdAt: .now)
        let object = try encodeObject(CarWrite(car))
        #expect(object["owner_id"] == nil)
        #expect(object["clearance"] as? String == "slammed" && object["trim"] is NSNull)
        let spec = try #require(object["spec_overrides"] as? [String: Any])
        // spec_overrides keys match the seed: hp, torque, weight, drivetrain, redline, gears.
        #expect(spec["hp"] as? Int == 300 && spec["torque"] as? Int == 250 && spec["torque_lb_ft"] == nil)
        #expect(object["mods"] as? [String] == ["tune"])
    }

    @Test func buildEntryClearsServiceFieldsWhenNotService() throws {
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 23, minute: 59))!
        var entry = BuildEntry(carID: CarID(), happenedOn: day, title: "Coilovers")
        entry.odometer = 1000
        entry.odometerUnit = .km
        entry.remindOn = day
        let object = try encodeObject(BuildEntryWrite(entry))
        #expect(object["happened_on"] as? String == "2026-03-14")
        #expect(object["is_service"] as? Bool == false)
        #expect(object["odometer"] is NSNull && object["odometer_unit"] is NSNull && object["remind_on"] is NSNull)
        #expect(object["cost_cents"] == nil)
    }

    @Test func buildEntryServiceKeepsOdometer() throws {
        var entry = BuildEntry(carID: CarID(), happenedOn: .now, title: "Oil")
        entry.isService = true
        entry.odometer = 61_200
        entry.odometerUnit = .mi
        let object = try encodeObject(BuildEntryWrite(entry))
        #expect(object["odometer"] as? Int == 61_200 && object["odometer_unit"] as? String == "mi")
        #expect(object["remind_on"] is NSNull)
    }

    @Test func buildEntryUnitDroppedWithoutOdometer() throws {
        var entry = BuildEntry(carID: CarID(), happenedOn: .now, title: "Oil")
        entry.isService = true
        entry.odometerUnit = .km
        #expect(try encodeObject(BuildEntryWrite(entry))["odometer_unit"] is NSNull)
    }

    @Test func listingRoundsCoarsePosition() throws {
        let write = ListingWrite(kind: .part, title: "Wheels", priceCents: 1, condition: .used, description: "",
                                 fits: Fitment(make: "Honda", model: nil, yearFrom: 2000, yearTo: 2009), carID: nil,
                                 region: "NJ", seller: UserID(), status: .active, category: .wheelsTires,
                                 near: Coordinate(latitude: 39.9387, longitude: -75.0230))
        let object = try encodeObject(write)
        #expect(object["lat_c"] as? Double == 39.9 && object["lng_c"] as? Double == -75.0)
        #expect(object["category"] as? String == "wheels_tires" && object["fits_model"] is NSNull)
        #expect(object["fits_year_from"] as? Int == 2000 && object["car_id"] is NSNull)
    }

    @Test func listingUpdateKeepsPositionAndSeller() throws {
        let write = ListingWrite(kind: .car, title: "E46", priceCents: 1, condition: .used, description: "", fits: nil,
                                 carID: CarID(), region: "", seller: nil, status: .sold)
        let object = try encodeObject(write)
        #expect(object["lat_c"] == nil && object["lng_c"] == nil && object["seller_id"] == nil)
        #expect(object["fits_make"] is NSNull && object["category"] is NSNull && object["status"] as? String == "sold")
    }
}

@Suite struct HelperTests {
    @Test func byteaRoundTrips() {
        let data = Data([0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF])
        #expect(Bytea.encode(data) == "\\x00017f80feff")
        #expect(Bytea.decode(Bytea.encode(data)) == data)
        #expect(Bytea.encode(Data()) == "\\x")
    }

    @Test(arguments: [nil, "", "00ff", "\\x", "\\xzz"])
    func byteaRejectsOtherForms(_ raw: String?) {
        #expect(Bytea.decode(raw) == Data())
    }

    @Test func byteaIgnoresTrailingNibble() {
        #expect(Bytea.decode("\\x0a0") == Data([0x0A]))
    }

    @Test(arguments: [
        ("civic", "civic"),
        ("  s2k  ", "s2k"),
        ("a,b(c)d*e%f\\g:h\"i'j_k", "abcdefghijk"),
        ("%%%", ""),
        ("Mercedes-Benz", "Mercedes-Benz"),
    ])
    func filterSafeStripsFilterSyntax(_ input: String, _ expected: String) {
        #expect(filterSafe(input) == expected)
    }

    @Test func filterSafeCapsLength() {
        #expect(filterSafe(String(repeating: "a", count: 200)).count == 60)
    }

    @Test func keyIsLowercase() {
        let id = UserID(raw: UUID(uuidString: uA.uppercased())!)
        #expect(id.key == uA)
    }
}
