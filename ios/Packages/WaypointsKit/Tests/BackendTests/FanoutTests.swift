import Foundation
import Testing
@testable import Backend

@Suite struct FanoutTests {
    @Test func everySubscriberGetsEveryValue() async {
        let fan = Fanout<Int>()
        let a = await fan.subscribe()
        let b = await fan.subscribe()
        await fan.send(1)
        await fan.send(2)
        var ia = a.makeAsyncIterator(), ib = b.makeAsyncIterator()
        #expect(await ia.next() == 1)
        #expect(await ia.next() == 2)
        #expect(await ib.next() == 1)
        #expect(await ib.next() == 2)
    }

    @Test func lateSubscriberGetsLatestOrInitial() async {
        let fan = Fanout<String>()
        await fan.send("old")
        await fan.send("new")
        var late = await fan.subscribe().makeAsyncIterator()
        #expect(await late.next() == "new")
        var seeded = await fan.subscribe(initial: "seed").makeAsyncIterator()
        #expect(await seeded.next() == "seed")
        #expect(await fan.latest == "new")
    }

    @Test func noValueBeforeFirstSend() async {
        let fan = Fanout<Int>()
        let stream = await fan.subscribe()
        await fan.send(5)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == 5) // nothing was yielded before the send
    }

    @Test func terminationDropsSubscriberAndFiresOnEmpty() async throws {
        let fan = Fanout<Int>()
        let (fired, fire) = AsyncStream<Void>.makeStream()
        await fan.onEmpty { fire.yield() }
        var stream: AsyncStream<Int>? = await fan.subscribe()
        #expect(await fan.hasSubscribers)
        _ = stream
        stream = nil
        var it = fired.makeAsyncIterator()
        _ = await it.next()
        #expect(await !fan.hasSubscribers)
    }

    @Test func tableReusesAndEvicts() async throws {
        let table = FanoutTable<String, Int>()
        let first = await table.fanout(for: "a")
        #expect(await table.fanout(for: "a") === first)
        #expect(await table.existing(for: "b") == nil)
        var stream: AsyncStream<Int>? = await first.subscribe()
        _ = stream
        stream = nil
        // Eviction hops through two tasks; poll briefly.
        for _ in 0..<100 where await table.existing(for: "a") != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await table.existing(for: "a") == nil)
        #expect(await table.fanout(for: "a") !== first)
    }
}
