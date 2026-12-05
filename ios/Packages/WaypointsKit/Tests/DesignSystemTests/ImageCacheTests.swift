import Foundation
import Testing
import UIKit
@testable import DesignSystem

@Suite struct ImageCacheTests {
    private let dir: URL
    private let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "imagecache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(_ i: Int) throws -> URL {
        let url = dir.appending(path: "\(i).png")
        try png.write(to: url)
        return url
    }

    @Test func hitServesWithoutRefetching() async throws {
        let cache = ImageCache()
        let url = try file(0)
        #expect(await cache.image(for: url) != nil)
        try FileManager.default.removeItem(at: url)
        #expect(await cache.image(for: url) != nil)
    }

    @Test func failuresAreNotCached() async throws {
        let cache = ImageCache()
        let url = dir.appending(path: "later.png")
        #expect(await cache.image(for: url) == nil)
        try png.write(to: url)
        #expect(await cache.image(for: url) != nil)
        let junk = dir.appending(path: "junk.png")
        try Data("not an image".utf8).write(to: junk)
        #expect(await cache.image(for: junk) == nil)
    }

    @Test func evictsTheOldestPastTheLimit() async throws {
        let cache = ImageCache()
        let urls = try (0...200).map(file)
        for u in urls { #expect(await cache.image(for: u) != nil) }
        for u in urls { try FileManager.default.removeItem(at: u) }
        #expect(await cache.image(for: urls[0]) == nil)     // the 201st insert dropped the first
        #expect(await cache.image(for: urls[1]) != nil)
        #expect(await cache.image(for: urls[200]) != nil)
    }

    @Test func concurrentRequestsShareOneLoad() async throws {
        let cache = ImageCache()
        let url = try file(7)
        async let a = cache.image(for: url)
        async let b = cache.image(for: url)
        let (x, y) = await (a, b)
        #expect(x != nil && x === y)
    }
}
