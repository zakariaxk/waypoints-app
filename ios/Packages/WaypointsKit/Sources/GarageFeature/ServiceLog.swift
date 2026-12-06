import Core
import DesignSystem
import Foundation
import UIKit
import UserNotifications

// GAR-16 service log, SET-3 units, SAFE-9 copy.

enum GarageCopy {
    /// SAFE-9: shown when the server refuses with `rateLimited`.
    static let rateLimited = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module)
    static let failed = String(localized: "That didn't go through. Check your connection and try again.", bundle: .module)
}

/// SET-3: weights and distances in the device's units.
enum GarageUnits {
    /// "3,705 lb" or "1,681 kg". Pounds only where the locale drives in miles; every
    /// other locale gets kilograms (SET-3 — never tons).
    static func weight(lb: Int) -> String {
        Measurement(value: Double(lb), unit: UnitMass.pounds)
            .converted(to: Locale.current.measurementSystem == .us ? .pounds : .kilograms)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    /// The odometer unit a new service entry starts in: miles where the locale drives in miles.
    static var defaultOdometer: OdometerUnit {
        switch Locale.current.measurementSystem {
        case .us, .uk: .mi
        default: .km
        }
    }

    /// An odometer reading as entered, in the unit read off the dash: "45,210 mi".
    static func odometer(_ value: Int, _ unit: OdometerUnit) -> String {
        "\(value.formatted(.number)) \(unit.rawValue)"
    }

    /// GAR-17: speeds in mph where the locale drives in miles, km/h elsewhere.
    static var drivesInMiles: Bool { defaultOdometer == .mi }
    static var speedSymbol: String { drivesInMiles ? "mph" : "km/h" }
    private static var speedUnit: UnitSpeed { drivesInMiles ? .milesPerHour : .kilometersPerHour }

    /// "157", in the unit `speedSymbol` names.
    static func speed(metersPerSecond: Double) -> String {
        Format.number(Measurement(value: metersPerSecond, unit: UnitSpeed.metersPerSecond).converted(to: speedUnit).value)
    }

    /// A speed typed in the locale's unit, in m/s.
    static func metersPerSecond(_ speed: Double) -> Double {
        Measurement(value: speed, unit: speedUnit).converted(to: .metersPerSecond).value
    }

    /// Cents from a typed amount; `nil` when it is not a non-negative number.
    static func cents(_ text: String) -> Int? {
        guard let value = try? Decimal(text.trimmingCharacters(in: .whitespaces), format: .number),
              value >= 0, value <= 20_000_000 else { return nil }
        return Int((NSDecimalNumber(decimal: value).doubleValue * 100).rounded())
    }
}

/// The local service reminder for a timeline entry. Scheduled on the device at 9:00 on the
/// chosen day; no server job.
enum ServiceReminder {
    static func identifier(_ id: BuildEntryID) -> String { "service-\(id)" }

    /// nil outside an app bundle (the unit test runner), where `UNUserNotificationCenter.current()` throws.
    private static var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    static func cancel(_ id: BuildEntryID) {
        center?.removePendingNotificationRequests(withIdentifiers: [identifier(id)])
    }

    /// The reminder for `entry` at 9:00 on its day; nil when it is not a service entry or the day has passed.
    static func request(for entry: BuildEntry, car: Car, now: Date = .now) -> UNNotificationRequest? {
        guard entry.isService, let day = entry.remindOn else { return nil }
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: day)
        parts.hour = 9
        guard let fireAt = Calendar.current.date(from: parts), fireAt > now else { return nil }
        let content = UNMutableNotificationContent()
        content.title = car.nickname ?? car.shortLabel
        content.body = String(localized: "Service reminder: \(entry.title)", bundle: .module)
        content.sound = .default
        if let url = Route.car(car.id).shareURL(host: nil) { content.userInfo = ["url": url.absoluteString] }
        return UNNotificationRequest(identifier: identifier(entry.id), content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    /// Replaces any reminder for `entry`; clears it when the entry has no future reminder day.
    static func sync(_ entry: BuildEntry, car: Car) async {
        cancel(entry.id)
        guard let request = request(for: entry, car: car), let center else { return }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            UserDefaults.standard.set(true, forKey: "notifications.asked")
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        case .denied:
            return
        default:
            break
        }
        try? await center.add(request)
    }
}
