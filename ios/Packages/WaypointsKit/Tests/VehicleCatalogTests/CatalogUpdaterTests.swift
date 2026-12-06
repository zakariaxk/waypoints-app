import CryptoKit
import Core
import Foundation
import Synchronization
import Testing
@testable import VehicleCatalog

/// Answers `URLSession.shared` for the hosts a test registers; everything else passes through.
final class HostStub: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)?
    static let handlers = Mutex<[String: Handler]>([:])
    static let installed: Void = { URLProtocol.registerClass(HostStub.self) }()

    static func serve(_ host: String, _ handler: @escaping Handler) {
        _ = installed
        handlers.withLock { $0[host] = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return handlers.withLock { $0[host] != nil }
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        guard let (code, body) = Self.handlers.withLock({ $0[url.host() ?? ""] })?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Serialized: these share UserDefaults, Application Support, and the vPIC host stub.
@Suite(.serialized) struct CatalogUpdaterTests {
    let fm = FileManager.default
    var live: URL { CatalogUpdater.support.appending(path: "catalog.sqlite") }
    var pending: URL { CatalogUpdater.support.appending(path: "catalog.next.sqlite") }

    private func reset() throws {
        try fm.createDirectory(at: CatalogUpdater.support, withIntermediateDirectories: true)
        try? fm.removeItem(at: live)
        try? fm.removeItem(at: pending)
        for key in [CatalogUpdater.checkedKey, CatalogUpdater.versionKey, CatalogUpdater.pendingVersionKey, SQLiteCatalog.bundledKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func config(_ host: String, key: String = "anon") -> AppConfig {
        AppConfig(supabaseURL: URL(string: "https://\(host)")!, supabaseAnonKey: key, gatewayURL: URL(string: "https://gw.test")!,
                  appVersion: "1")
    }

    /// Serves a manifest and its lzfse catalog on `host`.
    private func publish(_ host: String, version: String, body: Data, sha: String? = nil) {
        let digest = sha ?? SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let manifest = #"{"version":"\#(version)","url":"https://\#(host)/catalog.lzfse","sha256":"\#(digest)","bytes":\#(body.count)}"#
        HostStub.serve(host) { req in
            req.url!.lastPathComponent == "manifest.json" ? (200, Data(manifest.utf8)) : (200, body)
        }
    }

    private func packedFixture() throws -> (raw: Data, packed: Data) {
        let raw = try Data(contentsOf: try fixture())
        return (raw, try (raw as NSData).compressed(using: .lzfse) as Data)
    }

    @Test func newerCatalogDownloadsThenSwapsInOnNextLaunch() async throws {
        try reset()
        let (raw, packed) = try packedFixture()
        publish("update-ok.test", version: "2026.11.2", body: packed)
        UserDefaults.standard.set("2026.11.1", forKey: CatalogUpdater.versionKey)
        await CatalogUpdater.check(config: config("update-ok.test"))
        #expect(try Data(contentsOf: pending) == raw)
        #expect(UserDefaults.standard.string(forKey: CatalogUpdater.pendingVersionKey) == "2026.11.2")
        #expect(UserDefaults.standard.double(forKey: CatalogUpdater.checkedKey) > 0)
        #expect(UserDefaults.standard.string(forKey: CatalogUpdater.versionKey) == "2026.11.1")  // not until the swap

        CatalogUpdater.swapInPending()
        #expect(!fm.fileExists(atPath: pending.path))
        #expect(try Data(contentsOf: live) == raw)
        #expect(UserDefaults.standard.string(forKey: CatalogUpdater.versionKey) == "2026.11.2")
        // makeLive opens what was swapped in; a keyless config never checks the network.
        let service = VehicleCatalog.makeLive(config: config("never.test", key: ""))
        #expect(try await service.makes().count == 4)

        // A second swap over an existing catalog replaces it.
        try Data(raw).write(to: pending)
        CatalogUpdater.swapInPending()
        #expect(!fm.fileExists(atPath: pending.path) && fm.fileExists(atPath: live.path))
        try reset()
    }

    @Test(arguments: ["older", "same", "badsha", "notlzfse", "nomanifest", "garbage"])
    func checkIgnoresWhatItCannotUse(_ kind: String) async throws {
        try reset()
        let (raw, packed) = try packedFixture()
        let host = "update-\(kind).test"
        UserDefaults.standard.set("2026.11.10", forKey: CatalogUpdater.versionKey)
        switch kind {
        case "older": publish(host, version: "2026.11.9", body: packed)  // numeric: 9 < 10
        case "same": publish(host, version: "2026.11.10", body: packed)
        case "badsha": publish(host, version: "2027.1.1", body: packed, sha: String(repeating: "0", count: 64))
        case "notlzfse": publish(host, version: "2027.1.1", body: raw)
        case "garbage": HostStub.serve(host) { _ in (200, Data("not json".utf8)) }
        default: HostStub.serve(host) { _ in nil }
        }
        await CatalogUpdater.check(config: config(host))
        #expect(!fm.fileExists(atPath: pending.path))
        #expect(UserDefaults.standard.string(forKey: CatalogUpdater.pendingVersionKey) == nil)
        // Only a manifest that decoded counts as a check.
        let checked = UserDefaults.standard.double(forKey: CatalogUpdater.checkedKey) > 0
        #expect(checked == !["nomanifest", "garbage"].contains(kind))
        try reset()
    }

    @Test func backgroundCheckRunsAtMostDaily() async throws {
        try reset()
        let (_, packed) = try packedFixture()
        publish("daily.test", version: "1", body: packed)
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: CatalogUpdater.checkedKey)
        CatalogUpdater.checkInBackground(config: config("daily.test"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!fm.fileExists(atPath: pending.path))

        UserDefaults.standard.set(Date.now.timeIntervalSince1970 - 90_000, forKey: CatalogUpdater.checkedKey)
        CatalogUpdater.checkInBackground(config: config("daily.test"))
        for _ in 0..<50 where !fm.fileExists(atPath: pending.path) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(fm.fileExists(atPath: pending.path))
        try reset()
    }

    @Test func installedURLWithoutABundledSnapshot() throws {
        try reset()
        // The test bundle ships no catalog.sqlite.lzfse: only an expanded catalog counts.
        #expect(SQLiteCatalog.installedURL() == nil)
        #expect(VehicleCatalog.makeLive(config: config("never.test", key: "")) is PreviewVehicleCatalogService)
        try Data(contentsOf: try fixture()).write(to: live)
        #expect(SQLiteCatalog.installedURL() == live)
        try reset()
    }

    @Test func vinDecodesThroughVPICAndMatchesTheCatalog() async throws {
        let catalog = SQLiteCatalog(url: try fixture())
        let json = #"{"Results":[{"ModelYear":"2019","Make":"FORD","Model":"Mustang","Trim":""}]}"#
        HostStub.serve("vpic.nhtsa.dot.gov") { req in
            #expect(req.url!.path().hasSuffix("/1FA6P8CF5L5100001"))
            return (200, Data(json.utf8))
        }
        let d = try await catalog.decodeVIN("1fa6-p8cf-5l51-00001")
        #expect(d == VINDecode(year: 2019, make: "Ford", model: "Mustang", trim: nil, variantID: 103))

        HostStub.serve("vpic.nhtsa.dot.gov") { _ in (200, Data(#"{"Results":[{"ModelYear":"","Make":"","Model":""}]}"#.utf8)) }
        #expect(try await catalog.decodeVIN("1FA6P8CF5L5100001") == VINDecode())
        HostStub.serve("vpic.nhtsa.dot.gov") { _ in (200, Data(#"{"Results":[]}"#.utf8)) }
        await #expect(throws: WaypointsError.notFound) { try await catalog.decodeVIN("1FA6P8CF5L5100001") }
        HostStub.serve("vpic.nhtsa.dot.gov") { _ in nil }
        await #expect(throws: WaypointsError.offline) { try await catalog.decodeVIN("1FA6P8CF5L5100001") }
        HostStub.serve("vpic.nhtsa.dot.gov") { _ in (200, Data("<html>".utf8)) }
        await #expect(throws: (any Error).self) { try await catalog.decodeVIN("1FA6P8CF5L5100001") }
        HostStub.handlers.withLock { $0["vpic.nhtsa.dot.gov"] = nil }
    }
}

/// The catalog the app actually ships (ios/App/Resources/catalog.sqlite.lzfse). The simulator
/// may not read the source tree (Documents is privacy-protected), so the copy inside the last
/// app build counts too; with neither readable the suite is skipped.
enum ShippedCatalog {
    static let url: URL? = {
        let source = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../App/Resources/catalog.sqlite.lzfse").standardized
        let products = Bundle(for: HostStub.self).bundleURL.deletingLastPathComponent().path
            .replacingOccurrences(of: "/DerivedData/Waypoints-tests/", with: "/DerivedData/Waypoints/")
        let built = URL(filePath: products).appending(path: "Waypoints.app/catalog.sqlite.lzfse")
        return [source, built].first { (try? FileHandle(forReadingFrom: $0)) != nil }
    }()
}

@Suite(.enabled(if: ShippedCatalog.url != nil)) struct BundledSnapshotTests {
    let catalog: SQLiteCatalog

    init() throws {
        let raw = try (Data(contentsOf: ShippedCatalog.url!) as NSData).decompressed(using: .lzfse) as Data
        let url = FileManager.default.temporaryDirectory.appending(path: "shipped-\(UUID().uuidString).sqlite")
        try raw.write(to: url)
        catalog = SQLiteCatalog(url: url)
    }

    @Test func opensAndAnswersEveryQuery() async throws {
        let makes = try await catalog.makes()
        #expect(makes.count > 30)
        #expect(makes.map(\.name) == makes.map(\.name).sorted())
        let popular = try await catalog.popularMakes()
        #expect(!popular.isEmpty && popular.count <= 12)
        let ford = try #require(makes.first { $0.name == "Ford" })
        let models = try await catalog.models(of: ford.id)
        let mustang = try #require(models.first { $0.name == "Mustang" })
        let years = try await catalog.years(of: mustang.id)
        #expect(!years.isEmpty && years == years.sorted(by: >))
        let variants = try await catalog.variants(of: mustang.id, year: years[0])
        #expect(!variants.isEmpty && variants.allSatisfy { $0.make == "Ford" && $0.model == "Mustang" })
        #expect(try await catalog.variant(variants[0].id) == variants[0])
    }

    @Test func searchFindsCommonCars() async throws {
        for q in ["2019 mustang gt", "civic", "wrx", "miata", "golf gti", "corvette"] {
            #expect(!(try await catalog.search(q, limit: 8)).isEmpty, "\(q)")
        }
        let gt = try await catalog.search("2019 mustang gt", limit: 8)
        #expect(gt.allSatisfy { $0.year == 2019 && $0.model == "Mustang" })
    }
}
