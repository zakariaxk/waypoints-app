import Core
import Foundation

/// The rules of T2 and T7 that are not layout.
enum Chat {
    static let pageSize = 50
    /// MSG-1: one author's messages within five minutes share a header.
    static let groupWindow: TimeInterval = 5 * 60

    static func grouped(_ previous: Message, _ message: Message) -> Bool {
        previous.authorID == message.authorID && message.createdAt.timeIntervalSince(previous.createdAt) < groupWindow
    }

    /// MSG-1: a day divider goes above the first message and above each first of a new day.
    static func startsDay(_ previous: Message?, _ message: Message, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(previous.createdAt, inSameDayAs: message.createdAt)
    }

    /// MSG-11: your reaction flips; counts never go below zero and an empty one disappears.
    /// Returns the new counts and whether yours is now on.
    static func toggling(_ reaction: Reaction, in counts: [ReactionCount]) -> (counts: [ReactionCount], on: Bool) {
        var counts = counts
        guard let i = counts.firstIndex(where: { $0.reaction == reaction }) else {
            return (counts + [ReactionCount(reaction: reaction, count: 1, mine: true)], true)
        }
        if counts[i].mine {
            counts[i].count -= 1
            counts[i].mine = false
            if counts[i].count <= 0 { counts.remove(at: i) }
            return (counts, false)
        }
        counts[i].count += 1
        counts[i].mine = true
        return (counts, true)
    }

    /// Reaction chips in the fixed order of `Reaction.allCases`.
    static func ordered(_ counts: [ReactionCount]) -> [ReactionCount] {
        counts.sorted { Reaction.allCases.firstIndex(of: $0.reaction)! < Reaction.allCases.firstIndex(of: $1.reaction)! }
    }

    static let mentionLimit = 5

    /// MSG-5: members whose handle starts with the "@word" being typed at the end of the draft.
    static func mentions(in draft: String, among members: [Profile]) -> [Profile] {
        guard let word = draft.split(separator: " ", omittingEmptySubsequences: false).last, word.hasPrefix("@") else { return [] }
        let q = word.dropFirst().lowercased()
        return Array(members.filter { q.isEmpty || $0.handle.lowercased().hasPrefix(q) }.prefix(mentionLimit))
    }

    /// Replaces the "@word" being typed with the full handle and a space.
    static func complete(_ draft: String, with handle: String) -> String {
        var words = draft.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        words[words.count - 1] = "@\(handle) "
        return words.joined(separator: " ")
    }

    /// MSG-4 Reply: the first line quoted above whatever is already typed.
    static func reply(quoting body: String, draft: String) -> String {
        let quote = "> \(body.split(separator: "\n").first ?? "")\n"
        return quote + draft
    }

    /// The word on the T7 listing pin.
    static func status(of l: Listing) -> String {
        if l.isExpired() { return String(localized: "Expired", bundle: .module) }
        switch l.status {
        case .sold: return l.kind == .wanted ? String(localized: "Found", bundle: .module) : String(localized: "Sold", bundle: .module)
        case .removed: return String(localized: "Removed", bundle: .module)
        case .pending: return String(localized: "Pending", bundle: .module)
        case .active: return String(localized: "Active", bundle: .module)
        }
    }
}
