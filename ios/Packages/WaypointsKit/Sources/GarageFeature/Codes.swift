import Core
import DesignSystem
import PerformanceModel
import SwiftUI
import UIKit
import VisionKit

// SOC-9 codes, ICN-7 earned icons, GAR-15 share build.

// MARK: Profile links

/// `waypoints://profile/<uuid>` and the universal-link form `https://…/profile/<uuid>`.
/// AppShell's `DeepLink` is not importable from a feature, so the one path Garage scans is parsed here.
enum ProfileLink {
    static func url(for user: UserID) -> URL? { Route.profile(user).shareURL }

    static func userID(from string: String) -> UserID? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.scheme == "waypoints", let host = url.host(), !host.isEmpty { parts.insert(host, at: 0) }
        guard parts.count >= 2, parts[0] == "profile" else { return nil }
        return UserID(string: parts[1])
    }
}

// MARK: Scan (G11)

/// Reads a QR code with the camera (VisionKit). Hidden where the device can't scan.
struct CodeScanner: UIViewControllerRepresentable {
    let found: @MainActor (String) -> Void

    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        if !vc.isScanning { try? vc.startScanning() }
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: @MainActor (String) -> Void
        init(found: @escaping @MainActor (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case let .barcode(code) = item, let payload = code.payloadStringValue { found(payload) }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case let .barcode(code) = item, let payload = code.payloadStringValue { found(payload) }
        }
    }
}

/// The scan sheet: camera, one line of instruction, and an error line for codes that aren't profiles.
struct ScanSheet: View {
    let onProfile: (UserID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var wrongCode = false
    @State private var done = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                CodeScanner { payload in
                    guard !done else { return }
                    if let id = ProfileLink.userID(from: payload) {
                        done = true
                        onProfile(id)
                    } else {
                        wrongCode = true
                    }
                }
                .ignoresSafeArea()
                (wrongCode ? Text("That code isn't a Waypoints profile.", bundle: .module)
                    : Text("Point the camera at a friend's code.", bundle: .module))
                    .typeStyle(.sub)
                    .foregroundStyle(wrongCode ? Color.brake : Color.chalk)
                    .padding(Space.s12)
                    .overMapMaterial(in: RoundedRectangle(cornerRadius: Radius.r12, style: .continuous))
                    .padding(Space.margin)
            }
            .haptic(.tap, trigger: done)
            .navigationTitle(Text("Scan", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { QuietButton("Cancel") { dismiss() } } }
        }
    }
}

// MARK: ICN-7 earned icons

/// Achievement key → the vehicle silhouette it unlocks (plan 9.8; ProgressFeature holds the full
/// table including trails, which a profile does not show).
enum EarnedIcons {
    static let vehicle: [String: String] = [
        "first_meet": "lowrider", "host_3": "safety_car", "reports_10": "rally", "reports_50": "lifted_truck",
        "spots_25": "shooting_brake", "spots_100": "woody_wagon", "roads_5": "targa", "build_10": "restomod",
        "showdown_top10": "wide_body", "convoy_lead": "flatbed", "strip_12s": "drift", "strip_10s": "time_attack",
        "teams_join": "dually", "meets_5": "fastback_classic", "friends_5": "microcar", "convoy_3": "van_camper",
        "listing_1": "ute", "showdown_50": "gt_wing_hatch", "build_25": "rat_rod", "venue_5": "box_truck",
    ]

    /// Earned silhouettes, oldest first, without duplicates.
    static func names(_ achievements: [Achievement]) -> [String] {
        var seen = Set<String>()
        return achievements.sorted { $0.earnedAt < $1.earnedAt }.compactMap { vehicle[$0.key] }.filter { seen.insert($0).inserted }
    }
}

/// A horizontal strip of the marker icons a profile's owner has earned.
struct EarnedIconStrip: View {
    let names: [String]
    let paint: Color

    var body: some View {
        SectionLabel("ICONS")
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Space.s16) {
                ForEach(names, id: \.self) { name in
                    VStack(spacing: Space.s4) {
                        SilhouetteIcon(name, paint: paint)
                            .frame(width: Size.hitTarget, height: Size.hitTarget)
                        Text(verbatim: MapIconSet.title(name)).typeStyle(.foot).foregroundStyle(Color.dust)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("\(MapIconSet.title(name)) icon, earned", bundle: .module))
                }
            }
            .padding(.horizontal, Space.margin)
        }
    }
}

// MARK: Share cards (GAR-15, GAR-22, GAR-23, SPOT-7)

/// The frame every Garage share card uses: a 16:9 hero with a 3 pt bar along its foot, a title
/// block, the card's own detail, then the handle and "Waypoints".
struct ShareCard<Hero: View, Detail: View>: View {
    let bar: Color
    let title: Text
    let subtitle: Text?
    let handle: String?
    @ViewBuilder let hero: Hero
    @ViewBuilder let detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            ZStack(alignment: .bottom) {
                hero.frame(maxWidth: .infinity).aspectRatio(16.0 / 9.0, contentMode: .fit).clipped()
                Rectangle().fill(bar).frame(height: Size.paintBar)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.r20, style: .continuous))
            VStack(alignment: .leading, spacing: Space.s4) {
                title.typeStyle(.title).foregroundStyle(Color.chalk)
                subtitle?.typeStyle(.sub).foregroundStyle(Color.dust)
            }
            detail
            HStack {
                if let handle { Text(verbatim: "@\(handle)").typeStyle(.readoutS).foregroundStyle(Color.sodium) }
                Spacer()
                Text(verbatim: "Waypoints").typeStyle(.label).foregroundStyle(Color.dust)
            }
        }
        .padding(Space.margin)
        .frame(width: Size.row * 7)
        .background(Color.asphalt)
    }
}

/// A lead photo, or the painted silhouette on `concrete` when there is none.
struct ShareHero: View {
    let photo: UIImage?
    let silhouette: String
    let paint: Color
    var inset = Space.s48

    var body: some View {
        if let photo {
            Image(uiImage: photo).resizable().scaledToFill()
        } else {
            ZStack { Color.concrete; SilhouetteIcon(silhouette, paint: paint).padding(inset) }
        }
    }
}

/// GAR-15: the four estimates, each marked "est." with its range.
struct BuildCard: View {
    let car: Car
    let photo: UIImage?
    let estimate: Estimate?
    let handle: String?
    let silhouette: String

    var body: some View {
        ShareCard(bar: car.paint, title: Text(verbatim: car.title),
                  subtitle: car.nickname == nil ? nil : Text(verbatim: car.fullLabel), handle: handle) {
            ShareHero(photo: photo, silhouette: silhouette, paint: car.paint)
        } detail: {
            if let e = estimate {
                HStack(alignment: .top, spacing: Space.s12) {
                    cell(e.hp, Text("EST. HP", bundle: .module), digits: 0, unit: "hp")
                    cell(e.torque, Text("EST. TQ", bundle: .module), digits: 0, unit: "lb-ft")
                    cell(e.zeroToSixty, Text("EST. 0–60", bundle: .module), digits: 1, unit: "s")
                    cell(e.quarterET, Text("EST. ¼ MILE", bundle: .module), digits: 1, unit: "s")
                }
                Text("Estimates from stock specs and listed mods.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
            }
        }
    }

    private func cell(_ r: ClosedRange<Double>, _ label: Text, digits: Int, unit: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            label.typeStyle(.label).foregroundStyle(Color.dust)
            Text(readout: Format.range(r, fractionDigits: digits), token: .readoutS).foregroundStyle(Color.chalk)
            Text(verbatim: unit).typeStyle(.readoutS).foregroundStyle(Color.dust)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A shared image, identifiable so it can drive `.sheet(item:)`.
struct SharedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// The system share sheet for an image.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Share cards render in one pass: `ImageRenderer` does not wait for async images, so photos
/// download first.
@MainActor
enum ShareRender {
    static func photo(_ url: URL?) async -> UIImage? {
        guard let url, let loaded = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: loaded.0)
    }

    static func image(_ card: some View, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: card.environment(\.colorScheme, .dark))
        renderer.scale = scale
        return renderer.uiImage
    }
}

@MainActor
enum BuildShare {
    static func render(car: Car, photoURL: URL?, estimate: Estimate?, handle: String?, silhouette: String,
                       scale: CGFloat) async -> UIImage? {
        let photo = await ShareRender.photo(photoURL)
        return ShareRender.image(BuildCard(car: car, photo: photo, estimate: estimate, handle: handle, silhouette: silhouette),
                                 scale: scale)
    }
}

@MainActor
enum SpotShare {
    /// SPOT-7: lead photo or the silhouette, make and model, the count.
    static func render(make: String, model: String, count: Int, photoURL: URL?, handle: String?, silhouette: String,
                       scale: CGFloat) async -> UIImage? {
        let photo = await ShareRender.photo(photoURL)
        let card = ShareCard(bar: .sodium, title: Text(verbatim: "\(make) \(model)"),
                             subtitle: Text("\(count) spotted", bundle: .module), handle: handle) {
            ShareHero(photo: photo, silhouette: silhouette, paint: .dust)
        } detail: { EmptyView() }
        return ShareRender.image(card, scale: scale)
    }
}

@MainActor
enum GarageShare {
    /// GAR-22: a row of lead photos or painted silhouettes, the owner's name, the count.
    static func render(cars: [Car], photoURLs: [CarID: URL], name: String, count: Int, handle: String?,
                       silhouette: String, scale: CGFloat) async -> UIImage? {
        var photos: [CarID: UIImage] = [:]
        for car in cars { photos[car.id] = await ShareRender.photo(photoURLs[car.id]) }
        let title = name.isEmpty ? Text("Garage", bundle: .module) : Text("\(name)'s garage", bundle: .module)
        let card = ShareCard(bar: .sodium, title: title, subtitle: Text("\(count) cars", bundle: .module), handle: handle) {
            HStack(spacing: Space.s2) {
                ForEach(cars) { car in
                    ShareHero(photo: photos[car.id], silhouette: silhouette, paint: car.paint, inset: Space.s24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
        } detail: { EmptyView() }
        return ShareRender.image(card, scale: scale)
    }
}

@MainActor
enum CarShare {
    /// GAR-23: lead photo or the painted silhouette, the title, the mods count.
    static func render(car: Car, photoURL: URL?, handle: String?, silhouette: String, scale: CGFloat) async -> UIImage? {
        let photo = await ShareRender.photo(photoURL)
        let card = ShareCard(bar: .sodium, title: Text(verbatim: car.title),
                             subtitle: Text("\(car.mods.count) mods", bundle: .module), handle: handle) {
            ShareHero(photo: photo, silhouette: silhouette, paint: car.paint)
        } detail: { EmptyView() }
        return ShareRender.image(card, scale: scale)
    }
}
