import SwiftUI

// VehicleMarker, report badges, meet pins, and the cluster (plan 9.8).

/// How a vehicle marker is drawn.
public enum MarkerRole: Sendable, Hashable {
    case you
    case friend(name: String)
    case approximate
    case stranger
}

public struct VehicleMarker: View {
    let icon: String
    let paint: Color
    let role: MarkerRole
    let heading: Double?
    let moving: Bool
    let staleness: TimeInterval
    let selected: Bool
    let trail: String?
    let detail: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    public init(icon: String, paint: Color, role: MarkerRole, heading: Double? = nil, moving: Bool = false,
                staleness: TimeInterval = 0, selected: Bool = false, trail: String? = nil, detail: String? = nil) {
        self.icon = icon; self.paint = paint; self.role = role; self.heading = heading; self.moving = moving
        self.staleness = staleness; self.selected = selected; self.trail = trail; self.detail = detail
    }

    private var size: CGFloat {
        switch role {
        case .you: Size.Marker.you
        case .friend, .approximate: Size.Marker.friend
        case .stranger: Size.Marker.stranger
        }
    }

    private var rotates: Bool {
        switch role {
        case .you, .friend: true
        case .approximate, .stranger: false
        }
    }

    public var body: some View {
        VStack(spacing: Space.s2) {
            ZStack {
                if case .approximate = role {
                    Circle()
                        .strokeBorder(Color.xenon, style: StrokeStyle(lineWidth: Size.Marker.ring, dash: [4, 3]))
                        .frame(width: Size.Marker.approximateRing, height: Size.Marker.approximateRing)
                }
                if case .friend = role, moving, staleness < 60 {
                    Circle()
                        .stroke(Color.go, lineWidth: Size.Marker.ring)
                        .frame(width: size, height: size)
                        .scaleEffect(pulse ? 1.35 : 1)
                        .opacity(pulse ? 0 : 1)
                }
                if case .you = role {
                    Circle().stroke(Color.sodium, lineWidth: Size.Marker.ring).frame(width: size, height: size)
                }
                ZStack {
                    if let trail, trail != "none", moving, rotates {
                        TrailMark(trail)
                            .frame(width: size * 0.6, height: size * 0.6)
                            .offset(y: size * 0.68)
                    }
                    silhouette
                }
                .rotationEffect(.degrees(rotates ? (heading ?? 0) : 0))
            }
            .frame(width: max(size, Size.hitTarget), height: max(size, Size.hitTarget))
            if case let .friend(name) = role, !name.isEmpty {
                Text(readout: staleness >= 300 ? "\(name) · \(Int(staleness / 60))\(thinSpace)m" : name, token: .readoutS)
                    .foregroundStyle(Color.chalk)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(Color.tarmac, in: Capsule())
            }
        }
        .saturation(staleness >= 300 ? 1 - Opacity.staleDesaturation : 1)
        .scaleEffect(selected ? Size.Marker.selectedScale : 1)
        .motion(.sheet, value: selected)
        .mapShadow()
        .onAppear { startPulse() }
        .onChange(of: reduceMotion) { startPulse() }
        .accessibilityElement()
        .accessibilityLabel(accessibility)
        // Interactive annotations wrap this in a Button, which supplies the trait. Standalone
        // uses (your position, detail headers, route previews) are not buttons.
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The live ring is the only map loop; Reduce Motion stops it (plan 9.5).
    private func startPulse() {
        guard !reduceMotion else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { pulse = false }
            return
        }
        withAnimation(.easeOut(duration: Timing.livePulse).repeatForever(autoreverses: false)) { pulse = true }
    }

    /// "Maya, 2 miles north east, moving" (plan 9.12).
    private var accessibility: Text {
        let place = detail.map { ", \($0)" } ?? ""
        switch role {
        case .you: return Text("You", bundle: .module)
        case let .friend(name):
            if staleness >= 300 {
                return Text("\(name)\(place), last seen \(Int(staleness / 60)) minutes ago", bundle: .module)
            }
            return moving ? Text("\(name)\(place), moving", bundle: .module) : Text("\(name)\(place)", bundle: .module)
        case .approximate: return Text("Approximate location\(place)", bundle: .module)
        case .stranger: return Text("A driver nearby\(place)", bundle: .module)
        }
    }

    @ViewBuilder private var silhouette: some View {
        let shape = VehicleSilhouette(icon)
        let inner = size * 0.82
        switch role {
        case .stranger:
            shape.fill(Color.dust).frame(width: inner, height: inner)
        case .approximate:
            shape.fill(paint).frame(width: inner, height: inner).opacity(Opacity.approximate)
        case .you, .friend:
            shape.fill(paint)
                .overlay(shape.stroke(Color.chalk.opacity(0.7), lineWidth: Size.Marker.innerStroke))
                .background(shape.stroke(Color.asphalt, lineWidth: Size.Marker.keyline * 2))
                .frame(width: inner, height: inner)
        }
    }
}

/// A silhouette at any size, for palettes and inline badges.
public struct SilhouetteIcon: View {
    let name: String
    let paint: Color
    public init(_ name: String, paint: Color) { self.name = name; self.paint = paint }
    public var body: some View {
        VehicleSilhouette(name).fill(paint).aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

/// Report badge: shape encodes severity so color is not the only signal.
public struct ReportBadge: View {
    let kind: String
    public init(kind: String) { self.kind = kind }

    private var ink: Color {
        switch kind {
        case "speed_bump", "steep_entrance", "rough_road": .sodium
        case "help": .chalk
        default: .asphalt
        }
    }

    /// The spoken name of a report kind (plan 9.12).
    nonisolated static func name(_ kind: String) -> String {
        switch kind {
        case "help": String(localized: "A driver needs a hand", bundle: .module)
        case "closure": String(localized: "Closure", bundle: .module)
        case "pothole": String(localized: "Pothole", bundle: .module)
        case "speed_bump": String(localized: "Speed bump", bundle: .module)
        case "steep_entrance": String(localized: "Steep entrance", bundle: .module)
        case "rough_road": String(localized: "Rough road", bundle: .module)
        case "police": String(localized: "Police", bundle: .module)
        case "speed_camera": String(localized: "Speed camera", bundle: .module)
        case "red_light_camera": String(localized: "Red light camera", bundle: .module)
        case "fuel_e85": String(localized: "E85 fuel", bundle: .module)
        default: String(localized: "Hazard", bundle: .module)
        }
    }

    public var body: some View {
        let s = Size.Marker.reportBadge
        ZStack {
            switch kind {
            case "hazard", "closure", "pothole":
                RoundedRectangle(cornerRadius: Radius.r6).fill(Color.brake).frame(width: s * 0.8, height: s * 0.8)
                    .rotationEffect(.degrees(45))
            case "police", "speed_camera", "red_light_camera":
                RoundedRectangle(cornerRadius: Radius.r6).fill(Color.xenon).frame(width: s, height: s)
                    .overlay(alignment: .topTrailing) {
                        // The red-light camera carries a brake lamp so it reads apart from the speed camera.
                        if kind == "red_light_camera" {
                            Circle().fill(Color.brake).frame(width: s * 0.28, height: s * 0.28)
                                .overlay(Circle().strokeBorder(Color.asphalt, lineWidth: Size.Marker.keyline))
                                .offset(x: s * 0.1, y: -s * 0.1)
                        }
                    }
            case "help":
                // A help request: the only filled brake circle, ringed in chalk.
                Circle().fill(Color.brake).frame(width: s, height: s)
                    .overlay(Circle().strokeBorder(Color.chalk, lineWidth: Size.Marker.ring))
            case "fuel_e85":
                Circle().fill(Color.go).frame(width: s, height: s)
            default:
                Circle().fill(Color.tarmac).frame(width: s, height: s)
                    .overlay(Circle().strokeBorder(Color.sodium, lineWidth: Size.Marker.ring))
            }
            // The art fills about two thirds of its 24 pt grid, so it sits inside every badge shape.
            ReportGlyph(kind: kind, paint: ink)
                .frame(width: Size.Marker.reportGlyph, height: Size.Marker.reportGlyph)
        }
        .frame(width: Size.hitTarget, height: Size.hitTarget)
        .mapShadow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.name(kind)))
    }
}

/// Meet pin: a tarmac rounded square with a glyph per kind and the start time below.
public struct MeetPin: View {
    let kind: String
    let time: String?
    let live: Bool
    public init(kind: String, time: String? = nil, live: Bool = false) { self.kind = kind; self.time = time; self.live = live }

    public var body: some View {
        VStack(spacing: Space.s2) {
            MeetGlyph(kind: kind)
                .frame(width: Size.Marker.meetPin * 0.6, height: Size.Marker.meetPin * 0.6)
                .frame(width: Size.Marker.meetPin, height: Size.Marker.meetPin)
                .background(Color.tarmac, in: RoundedRectangle(cornerRadius: Radius.r12))
                .overlay(RoundedRectangle(cornerRadius: Radius.r12).strokeBorder(live ? Color.go : Color.seam, lineWidth: Size.Marker.ring))
            if let time {
                Text(readout: time, token: .readoutS).foregroundStyle(Color.chalk)
                    .padding(.horizontal, Space.s4).background(Color.tarmac, in: Capsule())
            }
        }
        .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget)
        .contentShape(Rectangle())
        .mapShadow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }

    private var accessibility: Text {
        let at = time.map { ", \($0)" } ?? ""
        let kindName: String = switch kind {
        case "cruise": String(localized: "Cruise", bundle: .module)
        case "hangout": String(localized: "Hangout", bundle: .module)
        case "track_day": String(localized: "Track day", bundle: .module)
        case "show": String(localized: "Show", bundle: .module)
        default: String(localized: "Meet", bundle: .module)
        }
        return live ? Text("\(kindName)\(at), happening now", bundle: .module) : Text("\(kindName)\(at)", bundle: .module)
    }
}

/// Cluster: a tarmac circle with a count.
public struct ClusterMarker: View {
    let count: Int
    public init(count: Int) { self.count = count }
    public var body: some View {
        Text(verbatim: "\(count)")
            .typeStyle(.readoutM)
            .foregroundStyle(Color.chalk)
            .frame(width: Size.Marker.cluster, height: Size.Marker.cluster)
            .background(Color.tarmac, in: Circle())
            .overlay(Circle().strokeBorder(Color.seam, lineWidth: Size.Marker.innerStroke))
            .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget)
            .contentShape(Circle())
            .mapShadow()
            .accessibilityLabel(Text("\(count) drivers", bundle: .module))
            .accessibilityHint(Text("Zooms in", bundle: .module))
            .accessibilityAddTraits(.isButton)
    }
}

/// The standard inline mention of a car: silhouette in paint color plus "2019 Mustang GT".
public struct CarBadge: View {
    let label: String
    let icon: String
    let paint: Color
    public init(_ label: String, icon: String = "coupe", paint: Color = .dust) {
        self.label = label; self.icon = icon; self.paint = paint
    }
    public var body: some View {
        HStack(spacing: Space.s4) {
            SilhouetteIcon(icon, paint: paint).frame(width: Size.inlineSilhouette, height: Size.inlineSilhouette)
            Text(verbatim: label).typeStyle(.sub).foregroundStyle(Color.dust).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Markers") {
    HStack(spacing: Space.s24) {
        VehicleMarker(icon: "pony", paint: Color(rgb: 0x1F6FD1), role: .you, heading: 30)
        VehicleMarker(icon: "suv", paint: Color(rgb: 0xC0392B), role: .friend(name: "Devon"), moving: true)
        VehicleMarker(icon: "hatch", paint: Color(rgb: 0xE5E5E5), role: .approximate)
        VehicleMarker(icon: "coupe", paint: .dust, role: .stranger)
        ReportBadge(kind: "speed_bump")
        MeetPin(kind: "meet", time: "8:00")
        ClusterMarker(count: 12)
    }
    .padding()
    .background(Color.asphalt)
}
