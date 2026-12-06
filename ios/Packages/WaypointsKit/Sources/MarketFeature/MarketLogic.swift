import CoreLocation
import Core
import DesignSystem
import Foundation

/// Whole dollars typed into a price or budget field (numeric keypad). Listing prices are USD.
enum Dollars {
    static let maximum = 99_999_999

    /// Cents for the typed text; nil when it is empty, not a whole number, or out of range,
    /// so a pasted huge number can't overflow.
    static func cents(_ text: String) -> Int? {
        guard let dollars = Int(text.trimmingCharacters(in: .whitespaces)), (0...maximum).contains(dollars) else { return nil }
        return dollars * 100
    }
}

/// SET-3: distances follow the device's locale.
enum Units {
    static var metric: Bool { Locale.current.measurementSystem == .metric }
    static func meters(_ distance: Int, metric: Bool = Units.metric) -> Int {
        Int((Double(distance) * (metric ? 1000 : 1609.344)).rounded())
    }
    static var name: String { metric ? "km" : "mi" }
    /// K1 distance chips, in the locale's unit (MKT-1).
    static let choices = [5, 25, 50, 100]
}

/// MKT-10: the newest listing the user has seen per kind, in defaults on this device only.
enum NewSince {
    static func key(_ kind: ListingKind) -> String { "market.seen.\(kind.rawValue)" }
    static func stamp(for kind: ListingKind, in defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: key(kind)) as? Date
    }
    static func mark(_ date: Date, for kind: ListingKind, in defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: key(kind))
    }
    /// Nothing is new on the first look at a kind.
    static func isNew(_ l: Listing, since lastSeen: Date?) -> Bool {
        guard let lastSeen else { return false }
        return l.createdAt > lastSeen
    }
}

/// The phone's last known position, rounded to 0.1 degree before it is used anywhere (MKT-1).
enum Coarse {
    static func here() -> Coordinate? {
        CLLocationManager().location.map { round(Coordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)) }
    }
    static func round(_ c: Coordinate) -> Coordinate {
        Coordinate(latitude: (c.latitude * 10).rounded() / 10, longitude: (c.longitude * 10).rounded() / 10)
    }
}

/// SAFE-9: the server's abuse limits get their own line; everything else gets the fallback.
func message(for error: any Error, fallback: String) -> String {
    (error as? WaypointsError) == .rateLimited ? String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module) : fallback
}

extension Set<ContentRef> {
    /// SAFE-3: a listing or its seller the user reported stays hidden for them.
    func hides(_ l: Listing) -> Bool {
        contains(ContentRef(kind: .listing, id: l.id.description)) || contains(.user(l.sellerID))
    }
}

extension ListingFilter {
    /// K1's query from the browse controls. Cars ignore fitment and part category; distance
    /// needs both a chip and a position.
    static func browse(kind: ListingKind, query: String, fitsCar: Car?, within: Int?, here: Coordinate?,
                       category: ListingCategory?, minPrice: String, maxPrice: String,
                       conditions: Set<ListingCondition>, metric: Bool = Units.metric) -> ListingFilter {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let near = within == nil ? nil : here
        return ListingFilter(kind: kind, query: trimmed.isEmpty ? nil : trimmed,
                             fits: kind == .car ? nil : fitsCar.map { Fitment(make: $0.make, model: $0.model, yearFrom: $0.year, yearTo: $0.year) },
                             near: near,
                             category: kind == .car ? nil : category,
                             radiusMeters: near == nil ? nil : within.map { Units.meters($0, metric: metric) },
                             minPriceCents: Dollars.cents(minPrice), maxPriceCents: Dollars.cents(maxPrice),
                             conditions: conditions)
    }
}

extension Fitment {
    /// "Honda Civic 1996–2000"; a single year when both ends match.
    var label: String {
        let years: String? = switch (yearFrom, yearTo) {
        case let (from?, to?): from == to ? "\(from)" : "\(from)–\(to)"
        case let (from?, nil): "\(from)"
        case let (nil, to?): "–\(to)"
        case (nil, nil): nil
        }
        return [make, model, years].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension Listing {
    /// MKT-2: what "Message seller" (or "Message" on a wanted ad) prefills in a new thread.
    var opener: String {
        kind == .wanted ? String(localized: "I have one.", bundle: .module)
            : String(localized: "Is this still available?", bundle: .module)
    }

    /// MKT-14: "Make an offer" prefills this; the buyer edits it before sending.
    var offer: String {
        String(localized: "Would you take \(Format.money(cents: priceCents)) for \(title)?", bundle: .module)
    }

    /// MKT-4: the car an edited listing stays tied to. Only a car listing keeps one, or the
    /// car page would still read "Listed for" (GAR-20) after it became a part or wanted ad.
    func keptCar(as kind: ListingKind, picked: CarID?) -> CarID? {
        kind == .car ? (picked ?? carID) : nil
    }

    /// "Make an offer" is for someone else's live part or car.
    func offersOffer(to viewer: UserID?) -> Bool {
        sellerID != viewer && kind != .wanted && status == .active && !isExpired()
    }

    /// The status word on K4 rows and the T7 pin.
    var statusText: String {
        if isExpired() { return String(localized: "Expired", bundle: .module) }
        switch status {
        case .sold: return kind == .wanted ? String(localized: "Found", bundle: .module) : String(localized: "Sold", bundle: .module)
        case .removed: return String(localized: "Removed", bundle: .module)
        case .pending: return String(localized: "Pending", bundle: .module)
        case .active: return String(localized: "Active", bundle: .module)
        }
    }
}

extension ListingCondition {
    var text: String {
        switch self {
        case .new: String(localized: "New", bundle: .module)
        case .used: String(localized: "Used", bundle: .module)
        case .forParts: String(localized: "For parts", bundle: .module)
        }
    }
}
