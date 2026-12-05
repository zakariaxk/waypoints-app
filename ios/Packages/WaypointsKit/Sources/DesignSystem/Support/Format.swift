import Foundation

/// Locale-aware numbers and money for user-facing text (SET-3). Distances, speeds, and
/// weights follow the device's locale through `Measurement`; these helpers cover the
/// plain numbers that `String(format:)` would print with a fixed decimal point.
///
/// Money is always USD: prices and costs are stored as bare cents with no currency, and
/// the market's price fields are labelled "$".
public enum Format {
    /// A number in the device's locale with a fixed number of fraction digits:
    /// "12.3" in the US, "12,3" in the EU.
    /// Halves round away from zero, and a value that rounds to zero prints without a sign
    /// ("0.0", never "-0.0").
    public static func number(_ value: Double, fractionDigits digits: Int = 0) -> String {
        let shown = rounded(value, digits)
        return (shown == 0 ? 0 : shown).formatted(.number.precision(.fractionLength(digits)))
    }

    /// A signed delta: "+1.2" or "-0.4", in the device's locale; "0" when it rounds to nothing.
    public static func delta(_ value: Double, fractionDigits digits: Int = 0) -> String {
        (rounded(value, digits) > 0 ? "+" : "") + number(value, fractionDigits: digits)
    }

    private static func rounded(_ value: Double, _ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (value * scale).rounded() / scale
    }

    /// Both ends of a range at the same precision: "8.4–9.1".
    public static func range(_ r: ClosedRange<Double>, fractionDigits digits: Int = 0) -> String {
        "\(number(r.lowerBound, fractionDigits: digits))–\(number(r.upperBound, fractionDigits: digits))"
    }

    /// "$1,299" — build costs and listing prices are USD cents.
    public static func money(cents: Int) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: "USD").precision(.fractionLength(0)).rounded(rule: .toNearestOrAwayFromZero))
    }
}
