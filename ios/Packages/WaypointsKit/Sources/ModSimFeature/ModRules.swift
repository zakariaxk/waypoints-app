import PerformanceModel

/// G6's switch rules, out of the view model so they can be tested: switching a mod on drops
/// what it conflicts with and any other forced-induction system; what it still needs is offered.
enum ModRules {
    /// `on` after flipping `mod`.
    static func toggling(_ mod: Mod, in on: Set<String>) -> Set<String> {
        guard !on.contains(mod.id) else { return on.subtracting([mod.id]) }
        var next = on.subtracting(mod.conflicts)
        for id in next {
            guard let other = ModCatalog.mod(id) else { continue }
            if other.conflicts.contains(mod.id) || (mod.category == .forcedInduction && other.category == .forcedInduction) {
                next.remove(id)
            }
        }
        next.insert(mod.id)
        return next
    }

    static func tuned(_ on: Set<String>) -> Bool { on.contains { ModCatalog.mod($0)?.category == .tune } }

    /// What `mod` needs that is not on, in the order to offer it: its required mods that this
    /// car can take (a required tune counts as met by any tune), then a Stage 1 tune if it needs
    /// one and none is on. Empty when nothing is missing or nothing on offer would satisfy it.
    static func missing(for mod: Mod, in on: Set<String>, available: [Mod]) -> [Mod] {
        let tuned = tuned(on)
        var out = mod.requires.filter { !on.contains($0) }
            .compactMap { id in available.first { $0.id == id } }
            .filter { $0.category != .tune || !tuned }
        if mod.requiresTune, !tuned, !out.contains(where: { $0.category == .tune }),
           let stage1 = available.first(where: { $0.category == .tune && $0.id.hasPrefix("tune_s1") }) {
            out.append(stage1)
        }
        return out
    }
}
