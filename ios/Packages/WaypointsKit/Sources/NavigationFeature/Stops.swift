import Core
import DesignSystem
import MapKit
import SwiftUI

// Stop on the way (NAV-16): fuel, EV charging, or food along the route, with the detour each adds.

enum StopKind: CaseIterable, Identifiable {
    case fuel, charging, food
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .fuel: LocalizedStringKey("Fuel")
        case .charging: LocalizedStringKey("EV charging")
        case .food: LocalizedStringKey("Food")
        }
    }
    var categories: [MKPointOfInterestCategory] {
        switch self {
        case .fuel: [.gasStation]
        case .charging: [.evCharger]
        case .food: [.restaurant, .cafe, .bakery]
        }
    }
}

struct Stop: Identifiable {
    let id = UUID()
    let name: String
    let coordinate: CLLocationCoordinate2D
    /// Seconds the trip grows by: the route via the stop minus the current route.
    let detour: TimeInterval
    /// The leg from the stop to the destination.
    var onward: MKRoute?
}

extension NavigationModel {
    nonisolated static func request(from origin: CLLocationCoordinate2D?, to end: CLLocationCoordinate2D) -> MKDirections.Request {
        let request = MKDirections.Request()
        request.source = origin.map { MKMapItem(placemark: MKPlacemark(coordinate: $0)) } ?? .forCurrentLocation()
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .automobile
        return request
    }

    /// MapKit's async calls hand back non-Sendable responses, so they run here, off the main
    /// actor, and only the routes come back (`sending`: nothing else holds them).
    nonisolated static func routes(_ request: sending MKDirections.Request) async -> sending [MKRoute] {
        (try? await MKDirections(request: request).calculate().routes) ?? []
    }

    /// Named points of interest for a request, as plain values. Throws what MapKit throws.
    nonisolated static func places(_ request: sending MKLocalPointsOfInterestRequest) async throws -> [(name: String, at: CLLocationCoordinate2D)] {
        try await MKLocalSearch(request: request).start().mapItems.map { ($0.name ?? "", $0.placemark.coordinate) }
    }

    /// Searches near three points of the route still ahead, then measures the four places closest
    /// to it (two `MKDirections` requests each). A newer search replaces one in flight.
    func findStops(_ kind: StopKind) {
        stopKind = kind
        stops = []
        stopsError = false
        stopTask?.cancel()
        guard let r = current else { return }
        var path = Self.sample(r.route.polyline, every: 20)
        guard !path.isEmpty else { return }
        if guiding, remaining > 0, r.route.distance > 0 {
            path.removeFirst(max(0, min(path.count - 1, Int(Double(path.count) * (1 - remaining / r.route.distance)))))
        }
        stopsLoading = true
        let base = arrival.timeIntervalSinceNow, origin = me, end = destination.cl
        let centers = (1...3).map { path[(path.count - 1) * $0 / 4] }
        stopTask = Task {
            var found: [Candidate] = []
            var failed = false
            for center in centers {
                let request = MKLocalPointsOfInterestRequest(center: center.cl, radius: 2000)
                request.pointOfInterestFilter = MKPointOfInterestFilter(including: kind.categories)
                do {
                    found += try await Self.places(request).map { Candidate(name: $0.name, at: $0.at, near: center) }
                } catch {
                    // "Nothing found" arrives as an error too; it is an empty result, not a failure.
                    if (error as? MKError)?.code != .placemarkNotFound { failed = true }
                }
            }
            let picks = Self.closest(found, limit: 4)
            var measured: [Stop] = []
            for c in picks {
                guard let there = await Self.routes(Self.request(from: origin, to: c.at)).first,
                      let onward = await Self.routes(Self.request(from: c.at, to: end)).first
                else { continue }
                measured.append(Stop(name: c.name, coordinate: c.at,
                                     detour: max(0, there.expectedTravelTime + onward.expectedTravelTime - base), onward: onward))
            }
            guard !Task.isCancelled else { return }
            stops = measured.sorted { $0.detour < $1.detour }
            stopsLoading = false
            stopsError = stops.isEmpty && (failed || !picks.isEmpty)
        }
    }

    /// A place found near a point of the route.
    struct Candidate {
        let name: String
        let at: CLLocationCoordinate2D
        let near: Coordinate
        var off: Double { near.distance(to: Coordinate(latitude: at.latitude, longitude: at.longitude)) }
    }

    /// The named places nearest the route, each place once (the three searches overlap).
    static func closest(_ found: [Candidate], limit: Int) -> [Candidate] {
        var unique: [Candidate] = []
        for c in found where !c.name.isEmpty
            && !unique.contains(where: { $0.at.latitude == c.at.latitude && $0.at.longitude == c.at.longitude }) {
            unique.append(c)
        }
        return Array(unique.sorted { $0.off < $1.off }.prefix(limit))
    }

    /// Routes to the stop first; reaching it carries on to the destination.
    func addStop(_ s: Stop) {
        stop = s
        calculate(from: me)
    }

    func removeStop() {
        stop = nil
        calculate(from: me)
    }

    /// The "Add a stop" sheet with results, for `waypoints://debug/stops`.
    #if DEBUG
    static func stopsSeed(_ env: AppEnvironment) -> NavigationModel {
        let model = NavigationModel(env: env, destination: Coordinate(latitude: 39.9412, longitude: -75.0246), name: "Cherry Hill Mall")
        model.stops = [
            Stop(name: "Wawa", coordinate: CLLocationCoordinate2D(latitude: 39.9336, longitude: -75.0412), detour: 120),
            Stop(name: "Sunoco", coordinate: CLLocationCoordinate2D(latitude: 39.9381, longitude: -75.0337), detour: 240),
            Stop(name: "Exxon", coordinate: CLLocationCoordinate2D(latitude: 39.9452, longitude: -75.0189), detour: 420),
        ]
        return model
    }
    #endif
}

struct StopsSheet: View {
    @Bindable var model: NavigationModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Sheet(Text("Add a stop", bundle: .module)) {
            VStack(alignment: .leading, spacing: Space.s12) {
                HStack(spacing: Space.s8) {
                    ForEach(StopKind.allCases) { kind in
                        Chip(kind.title, bundle: .module, isSelected: model.stopKind == kind) { model.findStops(kind) }
                    }
                }
                .padding(.horizontal, Space.margin)
                if model.stopsLoading {
                    SkeletonRow(hasLeading: false); SkeletonRow(hasLeading: false); SkeletonRow(hasLeading: false)
                } else if model.stopsError {
                    ErrorState(Text("Couldn't search along this route.", bundle: .module)) { model.findStops(model.stopKind) }
                } else if model.stops.isEmpty {
                    Text("Nothing along this route.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
                        .padding(.horizontal, Space.margin)
                } else {
                    ScrollView {
                        ForEach(model.stops) { s in
                            Button {
                                model.addStop(s)
                                dismiss()
                            } label: {
                                Row(Text(verbatim: s.name), trailing: {
                                    Text("+\(Int((s.detour / 60).rounded())) min", bundle: .module).typeStyle(.readoutS)
                                        .accessibilityLabel(Text("Adds \(Int((s.detour / 60).rounded())) minutes to the trip", bundle: .module))
                                })
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                }
            }
        }
    }
}
