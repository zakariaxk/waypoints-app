import Core
import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import VehicleCatalog

/// A tiny catalog with the schema `tools/catalog/write.go` produces.
private func fixture() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "catalog-\(UUID().uuidString).sqlite")
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    defer { sqlite3_close(db) }
    let sql = """
    CREATE TABLE make (id INTEGER PRIMARY KEY, name TEXT NOT NULL, popular_rank INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE model (id INTEGER PRIMARY KEY, make_id INTEGER NOT NULL, name TEXT NOT NULL, year_from INTEGER NOT NULL, year_to INTEGER NOT NULL);
    CREATE TABLE variant (id INTEGER PRIMARY KEY, model_id INTEGER NOT NULL, year INTEGER NOT NULL, trim TEXT, engine TEXT,
        displacement_l REAL, cylinders INTEGER, aspiration TEXT, drive TEXT, transmission TEXT, hp INTEGER, torque_lbft INTEGER,
        weight_lb INTEGER, redline INTEGER, gears_json TEXT, spec_source TEXT);
    CREATE VIRTUAL TABLE variant_fts USING fts5(text, content='', detail='none', tokenize='unicode61 remove_diacritics 2');
    INSERT INTO make VALUES (1, 'Ford', 1), (2, 'Chevrolet', 2), (3, 'BMW', 0), (4, 'Alfa Romeo', 0);
    INSERT INTO model VALUES (10, 1, 'Mustang', 2018, 2024), (11, 1, 'F-150', 2015, 2021), (20, 2, 'Camaro', 2016, 2024),
        (30, 3, '2002', 1968, 1976);
    INSERT INTO variant VALUES
        (100, 10, 2019, 'GT', '5.0 L V8', 5.0, 8, 'natural', 'rwd', '10-speed automatic', 460, 420, 3800, 7500,
         '[4.7,2.99,2.15,1.8,1.52,1.28,1.0,0.85,0.69,0.64]', 'epa'),
        (101, 10, 2019, 'EcoBoost', '2.3 L I4', 2.3, 4, 'turbo', 'rwd', '6-speed manual', 310, 350, 3500, NULL, NULL, NULL),
        (102, 10, 2024, 'GT', '5.0 L V8', 5.0, 8, 'natural', 'rwd', '6-speed manual', 480, 415, 3900, 7500, NULL, NULL),
        (103, 10, 2019, 'Bullitt', '5.0 L V8', 5.0, 8, 'natural', 'rwd', '6-speed manual', 480, 420, 3800, NULL, NULL, NULL),
        (110, 11, 2021, 'XLT', '5.0 L V8', 5.0, 8, 'natural', '4wd', '10-speed automatic', 400, 410, 5000, NULL, NULL, NULL),
        (200, 20, 2017, 'SS', '6.2 L V8', 6.2, 8, 'natural', 'rwd', '6-speed manual', 455, 455, 3700, NULL, 'not json', NULL),
        (300, 30, 1972, 'tii', NULL, NULL, NULL, 'steam', 'sideways', NULL, NULL, NULL, NULL, NULL, NULL, NULL);
    INSERT INTO variant_fts (rowid, text) VALUES
        (100, 'ford mustang gt'), (101, 'ford mustang ecoboost'), (102, 'ford mustang gt'), (103, 'ford mustang bullitt'),
        (110, 'ford f-150 xlt f150'), (200, 'chevrolet camaro ss chevy'), (300, 'bmw 2002 tii');
    """
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSDebugDescriptionErrorKey: String(cString: sqlite3_errmsg(db))])
    }
    return url
}

@Suite struct SQLiteCatalogTests {
    let catalog: SQLiteCatalog
    init() throws { catalog = SQLiteCatalog(url: try fixture()) }

    private func ids(_ q: String, limit: Int = 8) async throws -> [Int64] { try await catalog.search(q, limit: limit).map(\.id) }

    @Test func searchOrdersByYearThenPower() async throws {
        #expect(try await ids("mustang") == [102, 103, 100, 101])
        #expect(try await ids("mustang", limit: 2) == [102, 103])
    }

    @Test func yearFiltersAndWordsNarrow() async throws {
        #expect(try await ids("2019 mustang gt") == [100])
        #expect(try await ids("mustang 2019") == [103, 100, 101])
        #expect(try await ids("2024 Mustang") == [102])
    }

    @Test func normalisation() async throws {
        #expect(try await ids("MUSTANG GT") == [102, 100])
        #expect(try await ids("must") == [102, 103, 100, 101])         // prefix
        #expect(try await ids("f-150") == [110])
        #expect(try await ids("f150") == [110])
        #expect(try await ids("chevy") == [200])
        #expect(try await ids("  mustang,  \"gt\"  ") == [102, 100])   // punctuation and quotes are separators
        #expect(try await ids("mustang OR camaro").isEmpty)              // FTS operators are plain words
    }

    @Test func emptyOrYearOnlyFindsNothing() async throws {
        #expect(try await ids("").isEmpty)
        #expect(try await ids("2019").isEmpty)
        #expect(try await ids("!!!").isEmpty)
        #expect(try await ids("zonda").isEmpty)
        #expect(try await ids("2023 mustang").isEmpty)
    }

    @Test func yearShapedModelNameFallsBackToAWord() async throws {
        // "2002" parses as a year, finds no 2002 BMW, then matches the model name.
        #expect(try await ids("bmw 2002") == [300])
        // Outside 1950–2030 a number is a word, never a year.
        #expect(try await ids("mustang 1949").isEmpty)
    }

    @Test func makesAndModels() async throws {
        #expect(try await catalog.popularMakes().map(\.name) == ["Ford", "Chevrolet"])
        #expect(try await catalog.makes().map(\.name) == ["Alfa Romeo", "BMW", "Chevrolet", "Ford"])
        let models = try await catalog.models(of: 1)
        #expect(models.map(\.name) == ["Mustang", "F-150"])
        #expect(models.first == CatalogModel(id: 10, makeID: 1, name: "Mustang", yearFrom: 2018, yearTo: 2024))
        #expect(try await catalog.models(of: 99).isEmpty)
    }

    @Test func yearsAndVariants() async throws {
        #expect(try await catalog.years(of: 10) == [2024, 2019])
        #expect(try await catalog.variants(of: 10, year: 2019).map(\.id) == [101, 100, 103])
        #expect(try await catalog.variants(of: 10, year: 2000).isEmpty)
    }

    @Test func variantDecodesEveryColumn() async throws {
        let v = try #require(try await catalog.variant(100))
        #expect(v == CatalogVariant(id: 100, modelID: 10, make: "Ford", model: "Mustang", year: 2019, trim: "GT", engine: "5.0 L V8",
                                    displacementL: 5.0, cylinders: 8, aspiration: .natural, drive: .rwd,
                                    transmission: "10-speed automatic", hp: 460, torqueLbFt: 420, weightLb: 3800, redline: 7500,
                                    gears: [4.7, 2.99, 2.15, 1.8, 1.52, 1.28, 1.0, 0.85, 0.69, 0.64], specSource: "epa"))
        #expect(try await catalog.variant(110)?.drive == .fourWD)
        #expect(try await catalog.variant(999) == nil)
    }

    @Test func nullsAndUnknownValuesDecodeAsNil() async throws {
        let v = try #require(try await catalog.variant(300))
        #expect(v.engine == nil && v.displacementL == nil && v.cylinders == nil && v.hp == nil && v.gears == nil)
        #expect(v.aspiration == nil && v.drive == nil && v.trim == "tii")
        #expect(try await catalog.variant(200)?.gears == nil)   // malformed gears_json
    }

    @Test func missingFileThrows() async {
        let missing = SQLiteCatalog(url: URL(filePath: "/nonexistent/catalog.sqlite"))
        await #expect(throws: WaypointsError.self) { try await missing.makes() }
    }
}

@Suite struct VINTests {
    @Test func decodeRejectsWrongLengthBeforeTheNetwork() async {
        for vin in ["", "1FA6P8CF5L510000", "1FA6P8CF5L51000012"] {
            await #expect(throws: WaypointsError.invalid("vin")) {
                _ = try await VINDecoder.decode(vin) { _, _, _ in nil }
            }
        }
    }

    @MainActor @Test func scannerFindsAVIN() {
        let vin = VINScanner.Coordinator.vin
        #expect(vin("1FA6P8CF5L5100001") == "1FA6P8CF5L5100001")
        #expect(vin("vin: 1fa6p8cf5l5100001.") == "1FA6P8CF5L5100001")
        #expect(vin("1FA6 P8CF 5L51 00001") == "1FA6P8CF5L5100001")
        // The first window holds an I; the next one is the VIN.
        #expect(vin("I1FA6P8CF5L5100001") == "1FA6P8CF5L5100001")
        #expect(vin("1FA6P8CF5L510000") == nil)
        #expect(vin("ABCDEFGHJKLMNPRST") == nil)   // no digit
        #expect(vin("1FA6P8CF5L51000O1") == nil)   // O is never in a VIN
    }
}

@Suite struct PaintTests {
    @Test func sixteenFamiliesWithValidUniqueHex() {
        #expect(PaintFamily.allCases.count == 16)
        let hexes = PaintFamily.allCases.map(\.hex)
        #expect(Set(hexes).count == 16)
        #expect(hexes.allSatisfy { $0.count == 7 && $0.hasPrefix("#") && $0.dropFirst().allSatisfy(\.isHexDigit) })
    }

    @Test func hexStringRoundTrips() {
        for f in PaintFamily.allCases {
            let v = UInt32(f.hex.dropFirst(), radix: 16)!
            let c = Color(.sRGB, red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
            #expect(c.hexString == f.hex)
        }
        #expect(Color(.sRGB, red: 1.2, green: -0.1, blue: 0.5).hexString == "#FF0080")
    }
}
