import SunlineCore
import SwiftUI

/// An offline orthographic globe of the flight: land, the great-circle route, the
/// solar-event markers, and — following the scrubbed instant — the day/night
/// terminator and the aircraft's position.
///
/// The globe can be spun: drag to rotate the projection centre in longitude and
/// latitude (clamped so the poles never flip), double-tap to snap back to the route
/// midpoint. Rotation invalidates every projected coordinate, so the scene is
/// re-projected from cached, centre-independent source geometry each time the centre
/// moves — 5,129 land vertices plus the route and markers, measured and surfaced in the
/// diagnostics panel. Scrubbing time, which leaves the centre fixed, still only
/// recomputes the terminator and aircraft — a few hundred points.
struct RouteMapView: View {
    let plan: FlightPlan
    let report: SolarEventReport
    /// The observable model, read only for `selectedTime` (the scrub position) and
    /// written only to record the measured per-frame costs.
    let model: FlightReportModel

    /// Land is the same for every flight, so it is loaded once for the whole app.
    private static let land = LandGeometry.bundled()

    /// Centre-independent source geometry (coordinates), rebuilt only when the report
    /// changes. Projected into `scene` on every centre change.
    @State private var source: MapSource?
    /// The scene projected for `center`, cached so a time scrub (centre unchanged) does
    /// not re-project the land.
    @State private var scene: MapScene?
    /// The projection centre — the route midpoint until the globe is dragged.
    @State private var center: Coordinate?
    /// The centre a drag started from, so the whole drag is measured from one anchor.
    @State private var dragAnchor: Coordinate?

    @Environment(\.colorScheme) private var colorScheme

    @ScaledMetric(relativeTo: .body) private var markerSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var aircraftSize: CGFloat = 13

    var body: some View {
        GeometryReader { geo in
            let layout = MapLayout(size: geo.size)
            let selected = model.selectedTime
            ZStack {
                Canvas { context, _ in
                    guard let scene else { return }
                    draw(scene: scene, at: selected, layout: layout, into: &context)
                }
                if let scene {
                    eventMarkers(scene: scene, layout: layout)
                    aircraft(scene: scene, at: selected, layout: layout)
                }
            }
            .contentShape(Rectangle())
            .gesture(rotationGesture(radius: layout.radius))
            .onTapGesture(count: 2) { resetCenter() }
        }
        .frame(height: 340)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.allowsDirectInteraction)
        .onChange(of: report, initial: true) { _, _ in rebuildSource() }
        .onChange(of: center) { _, _ in reproject() }
    }

    private var accessibilityLabel: String {
        "Route globe from \(plan.departure?.identifier ?? "departure") to "
            + "\(plan.arrival?.identifier ?? "arrival"), with the day/night terminator and "
            + "the aircraft at the selected time. Drag to rotate; double-tap to recentre."
    }

    // MARK: - Rotation

    /// Drag the globe to move the projection centre: horizontal drag rotates longitude,
    /// vertical drag rotates latitude, at roughly 90° per disc radius of travel. Latitude
    /// is clamped short of the poles so the globe never flips through them.
    private func rotationGesture(radius: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard let source else { return }
                let anchor = dragAnchor ?? center ?? source.defaultCenter
                if dragAnchor == nil { dragAnchor = anchor }
                let gain = 90.0
                let scale = Double(max(1, radius))
                let deltaLongitude = -Double(value.translation.width) / scale * gain
                let deltaLatitude = Double(value.translation.height) / scale * gain
                center = Coordinate(
                    latitude: min(89, max(-89, anchor.latitude + deltaLatitude)),
                    longitude: Self.wrapLongitude(anchor.longitude + deltaLongitude))
            }
            .onEnded { _ in dragAnchor = nil }
    }

    private func resetCenter() {
        guard let source else { return }
        dragAnchor = nil
        center = source.defaultCenter
    }

    private static func wrapLongitude(_ value: Double) -> Double {
        let wrapped = (value + 540).truncatingRemainder(dividingBy: 360)
        return (wrapped < 0 ? wrapped + 360 : wrapped) - 180
    }

    // MARK: - Scene lifecycle

    private func rebuildSource() {
        let built = MapSource.build(plan: plan, report: report, land: Self.land)
        source = built
        center = built.defaultCenter
        scene = built.scene(center: built.defaultCenter)
        measureScrubCost()
        measureReprojectCost()
    }

    private func reproject() {
        guard let source, let center else { return }
        scene = source.scene(center: center)
    }

    // MARK: - Canvas layers

    private func draw(
        scene: MapScene, at instant: Date, layout: MapLayout, into context: inout GraphicsContext
    ) {
        let disc = Path(ellipseIn: layout.discRect)

        // Ocean base, then everything clipped to the globe's edge.
        context.fill(disc, with: .color(Self.oceanColor))
        var globe = context
        globe.clip(to: disc)

        // Land, muted. One path filled non-zero, so lakes carved by oppositely-wound
        // rings subtract cleanly.
        var land = Path()
        for polygon in scene.land { MapMath.addClosed(polygon, to: &land, layout: layout) }
        globe.fill(land, with: .color(Self.landColor))

        // Day/night for the scrubbed instant. One side is the clipped cap, the other its
        // complement (the disc with that cap punched out, filled even-odd) — so each side
        // is painted exactly once and the translucent tones never stack into mud. The
        // boundary between the two fills *is* the terminator; it needs no separate stroke,
        // which from a night-side view would wrap the fully-visible terminator ring into a
        // distracting loop.
        let frame = scene.frameGeometry(at: instant, plan: plan)
        if let cap = frame.cap {
            var capPath = Path()
            MapMath.addClosed(cap, to: &capPath, layout: layout)
            globe.fill(capPath, with: frame.capIsDay ? dayShading : Self.nightShading)

            var complement = disc
            MapMath.addClosed(cap, to: &complement, layout: layout)
            globe.fill(
                complement, with: frame.capIsDay ? Self.nightShading : dayShading,
                style: FillStyle(eoFill: true))
        } else {
            globe.fill(disc, with: frame.wholeDiscIsDay ? dayShading : Self.nightShading)
        }

        // Route: solid between resolved waypoints, dashed across unresolved gaps.
        for segment in scene.route {
            var path = Path()
            MapMath.addOpen(segment.points, to: &path, layout: layout)
            let style =
                segment.isGap
                ? StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 4])
                : StrokeStyle(lineWidth: 2, lineCap: .round)
            globe.stroke(path, with: .color(.primary.opacity(0.75)), style: style)
        }

        // A hairline rim so the globe reads as a sphere in both themes.
        context.stroke(disc, with: .color(.primary.opacity(0.12)), lineWidth: 1)
    }

    private func eventMarkers(scene: MapScene, layout: MapLayout) -> some View {
        ForEach(scene.markers) { marker in
            Image(systemName: marker.symbol)
                .font(.system(size: marker.isNearMiss ? markerSize * 0.82 : markerSize))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(
                    marker.isNearMiss ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)
                )
                .padding(2)
                .background(.background.opacity(0.7), in: Circle())
                .position(layout.point(marker.point))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func aircraft(scene: MapScene, at instant: Date, layout: MapLayout)
        -> some View
    {
        if let state = plan.state(at: instant),
            let projected = scene.projection.project(state.coordinate)
        {
            // The `airplane` glyph's nose points east; rotate it to the aircraft's
            // heading *as it reads on screen*, computed from the projected displacement so
            // the globe's foreshortening near the limb is accounted for automatically.
            Image(systemName: "airplane")
                .font(.system(size: aircraftSize, weight: .black))
                .foregroundStyle(.tint)
                .rotationEffect(.radians(headingOnScreen(scene: scene, at: instant)))
                .padding(4)
                .background(.background, in: Circle())
                .position(layout.point(projected))
                .allowsHitTesting(false)
        }
    }

    /// The aircraft's on-screen heading in radians, measured clockwise from the glyph's
    /// default (east) orientation. Taken from where the track projects a minute either
    /// side of `instant`, so it follows the great-circle route on the tilted globe; falls
    /// back to due north if that displacement is undefined (both samples culled, or the
    /// aircraft momentarily stationary).
    private func headingOnScreen(scene: MapScene, at instant: Date) -> Double {
        let step: TimeInterval = 60
        let before = max(plan.startTime, instant - step)
        let after = min(plan.endTime, instant + step)
        guard after > before,
            let from = plan.state(at: before).flatMap({ scene.projection.project($0.coordinate) }),
            let to = plan.state(at: after).flatMap({ scene.projection.project($0.coordinate) }),
            from != to
        else { return -.pi / 2 }
        // Disc `y` is north-up; screen `y` is down, hence the sign flip on the northward
        // component.
        return atan2(-(to.y - from.y), to.x - from.x)
    }

    // MARK: - Cost measurement

    /// Measure the per-frame scrub work (terminator + aircraft geometry) once and hand it
    /// to the model for the diagnostics panel, so the "is it smooth?" question is answered
    /// with a number rather than a claim.
    private func measureScrubCost() {
        guard let scene else { return }
        let start = plan.startTime
        let total = max(1, plan.endTime.timeIntervalSince(start))
        let iterations = 300
        let elapsed = ContinuousClock().measure {
            for index in 0..<iterations {
                let instant = start.addingTimeInterval(total * Double(index) / Double(iterations))
                _ = scene.frameGeometry(at: instant, plan: plan)
                _ = plan.state(at: instant)?.coordinate
            }
        }
        model.mapScrubMicroseconds = Self.microseconds(elapsed, over: iterations)
    }

    /// Measure the cost of one rotation frame — a full re-projection of the cached source
    /// geometry (land, route, markers) at a fresh centre — so the "does spinning stutter?"
    /// question is likewise answered with a number.
    private func measureReprojectCost() {
        guard let source else { return }
        let centres = stride(from: 0.0, to: 360.0, by: 30.0).map {
            Coordinate(latitude: 20, longitude: $0 - 180)
        }
        let elapsed = ContinuousClock().measure {
            for centre in centres { _ = source.scene(center: centre) }
        }
        model.mapReprojectMicroseconds = Self.microseconds(elapsed, over: centres.count)
    }

    private static func microseconds(_ duration: Duration, over iterations: Int) -> Double {
        let (seconds, atto) = duration.components
        return (Double(seconds) * 1_000_000 + Double(atto) * 1e-12) / Double(iterations)
    }

    // MARK: - Palette (semantic; correct in light and dark)

    /// Neutral base tones that adapt to the theme on their own.
    private static let oceanColor = Color(.systemGray5)
    private static let landColor = Color(.systemGray3)
    /// A translucent indigo that shades the night cap over either base, deepening the
    /// contrast so night reads clearly in dark mode too.
    private static let nightColor = Color(red: 0.09, green: 0.11, blue: 0.28).opacity(0.42)
    private static let nightShading = GraphicsContext.Shading.color(nightColor)
    /// A warm amber for the day side in dark mode. The light-mode day is the app tint at
    /// low opacity — a cream over the pale base — but that same translucent tint over the
    /// near-black dark base reads as muddy olive, so dark mode paints an explicit warm
    /// tone that stays legibly sunlit.
    private static let darkDayColor = Color(red: 0.85, green: 0.61, blue: 0.24).opacity(0.42)
    private var dayShading: GraphicsContext.Shading {
        colorScheme == .dark ? .color(Self.darkDayColor) : .style(.tint.opacity(0.28))
    }
}

// MARK: - Centre-independent source geometry

/// Everything on the globe as *coordinates*, sampled once from the plan and report and
/// held independent of the projection centre. Projecting it into a ``MapScene`` for a
/// given centre is the only work rotation repeats.
struct MapSource {
    let land: [[Coordinate]]
    let route: [RouteSample]
    let markers: [MarkerSource]
    let defaultCenter: Coordinate

    private static let routeSampleCount = 256

    static func build(plan: FlightPlan, report: SolarEventReport, land: LandGeometry) -> MapSource {
        let geodesy = SphericalGeodesy()
        return MapSource(
            land: land.rings,
            route: sampleRoute(plan: plan, geodesy: geodesy),
            markers: sampleMarkers(report: report),
            defaultCenter: routeCenter(plan: plan, geodesy: geodesy))
    }

    /// Project every layer for `center`. Cheap enough to run per rotation frame — no
    /// astronomy, just the hemisphere clip and dot products over a few thousand vertices.
    func scene(center: Coordinate) -> MapScene {
        let projection = OrthographicProjection(center: center)
        return MapScene(
            projection: projection,
            land: land.flatMap { projection.clippedToVisibleHemisphere($0) },
            route: projectRoute(projection: projection),
            markers: projectMarkers(projection: projection))
    }

    // MARK: Sampling (once)

    private static func routeCenter(plan: FlightPlan, geodesy: some Geodesy) -> Coordinate {
        if let departure = plan.departure?.coordinate, let arrival = plan.arrival?.coordinate {
            return geodesy.interpolate(from: departure, to: arrival, fraction: 0.5)
        }
        return plan.departure?.coordinate ?? Coordinate(latitude: 0, longitude: 0)
    }

    private static func sampleRoute(plan: FlightPlan, geodesy: some Geodesy) -> [RouteSample] {
        let start = plan.startTime
        let total = max(1, plan.endTime.timeIntervalSince(start))
        return (0...routeSampleCount).map { index in
            let instant = start.addingTimeInterval(total * Double(index) / Double(routeSampleCount))
            let state = plan.state(at: instant, using: geodesy)
            return RouteSample(coordinate: state?.coordinate, isGap: state?.unresolvedGapID != nil)
        }
    }

    private static func sampleMarkers(report: SolarEventReport) -> [MarkerSource] {
        var markers: [MarkerSource] = []
        for event in report.events {
            markers.append(
                MarkerSource(
                    id: event.id, coordinate: event.coordinate,
                    symbol: event.kind == .sunrise ? "sunrise.fill" : "sunset.fill",
                    isNearMiss: false))
        }
        for nearMiss in report.nearMisses {
            markers.append(
                MarkerSource(
                    id: nearMiss.id, coordinate: nearMiss.coordinate,
                    symbol: "sun.horizon.fill", isNearMiss: true))
        }
        return markers
    }

    // MARK: Projection (per centre)

    private func projectRoute(projection: OrthographicProjection) -> [RouteSegment] {
        var segments: [RouteSegment] = []
        var current: [ProjectedPoint] = []
        var currentIsGap = false

        func flush() {
            if current.count >= 2 {
                segments.append(RouteSegment(points: current, isGap: currentIsGap))
            }
            current = []
        }

        for sample in route {
            guard let coordinate = sample.coordinate,
                let point = projection.project(coordinate)
            else {
                flush()
                continue
            }
            if current.isEmpty {
                currentIsGap = sample.isGap
            } else if sample.isGap != currentIsGap {
                // Repeat the boundary point so the solid and dashed runs meet.
                let boundary = current.last!
                flush()
                current = [boundary]
                currentIsGap = sample.isGap
            }
            current.append(point)
        }
        flush()
        return segments
    }

    private func projectMarkers(projection: OrthographicProjection) -> [EventMarker] {
        markers.compactMap { source in
            projection.project(source.coordinate).map {
                EventMarker(
                    id: source.id, point: $0, symbol: source.symbol, isNearMiss: source.isNearMiss)
            }
        }
    }
}

struct RouteSample {
    let coordinate: Coordinate?
    let isGap: Bool
}

struct MarkerSource {
    let id: AnyHashable
    let coordinate: Coordinate
    let symbol: String
    let isNearMiss: Bool
}

// MARK: - Projected scene (one centre)

/// Everything on the globe projected for one centre. The land, route and markers are
/// fixed until the centre moves; the day/night caps are recomputed per frame from
/// ``frameGeometry(at:plan:)``.
struct MapScene {
    let projection: OrthographicProjection
    /// Coastline outlines clipped to the visible hemisphere and closed along the rim.
    let land: [[ProjectedPoint]]
    /// The interpolated flight path, split into runs by visibility and gap state.
    let route: [RouteSegment]
    /// Event and near-miss markers at their projected coordinates.
    let markers: [EventMarker]

    private static let terminatorSampleCount = 180

    /// The day/night cap for `instant` — the only geometry that changes as time is
    /// scrubbed. Which physical side the cap is depends only on the Sun and the instant,
    /// never on the viewing centre, so rotating the globe cannot swap day for night.
    func frameGeometry(at instant: Date, plan: FlightPlan) -> FrameGeometry {
        let subsolar = SolarEphemeris.subsolarPoint(on: instant)
        let altitude = plan.state(at: instant)?.altitudeInMeters ?? 0
        let depression = MapMath.averageDepressionDegrees(altitudeInMeters: altitude)
        let radiusDegrees = 90.0 + depression

        let ring = SphericalCircle.points(
            around: subsolar, angularRadiusDegrees: radiusDegrees, count: Self.terminatorSampleCount
        )

        // Whether the disc centre itself is in daylight is a fact about the Sun alone.
        let centerIsDay =
            MapMath.angularDistanceDegrees(projection.center, subsolar) <= radiusDegrees

        // The clip returns one side of the terminator, but *which* side flips between the
        // day cap and the 2-D-enclosed region as the terminator goes from partly to mostly
        // visible. Rather than predict that, read it back: the cap is daylight exactly when
        // it agrees with the centre — it encloses the centre and the centre is day, or it
        // excludes the centre (so it is the far side) and the centre is night.
        let cap = projection.clippedToVisibleHemisphere(ring).first
        let capIsDay = cap.map { MapMath.enclosesOrigin($0) == centerIsDay } ?? false

        return FrameGeometry(cap: cap, capIsDay: capIsDay, wholeDiscIsDay: centerIsDay)
    }
}

/// The per-frame geometry: one day/night cap (its complement is the rest of the disc).
/// The aircraft glyph is derived separately in the view.
struct FrameGeometry {
    /// One side of the terminator, clipped to the visible disc, or `nil` when the
    /// terminator is off the visible hemisphere entirely (the whole disc is one side).
    let cap: [ProjectedPoint]?
    /// Whether `cap` is the day side (`true`) or the night side.
    let capIsDay: Bool
    /// When `cap` is `nil`, whether the whole visible disc is day.
    let wholeDiscIsDay: Bool
}

struct RouteSegment: Identifiable {
    let id = UUID()
    let points: [ProjectedPoint]
    let isGap: Bool
}

struct EventMarker: Identifiable {
    let id: AnyHashable
    let point: ProjectedPoint
    let symbol: String
    let isNearMiss: Bool
}

// MARK: - Screen layout

/// Maps unit-disc coordinates (`x` east, `y` north, radius 1) to screen points,
/// centring a square globe in the available space and flipping `y` so north is up.
struct MapLayout {
    let center: CGPoint
    let radius: CGFloat

    init(size: CGSize) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = min(size.width, size.height) / 2 * 0.97
    }

    var discRect: CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    func point(_ p: ProjectedPoint) -> CGPoint {
        CGPoint(x: center.x + p.x * radius, y: center.y - p.y * radius)
    }
}

// MARK: - Rendering geometry (screen-space assembly of the projected scene)

/// Pure 2-D helpers for turning projected coordinates into fillable/strokable paths. No
/// astronomy or geodesy lives here — the spherical work, including clipping a ring to the
/// visible hemisphere, is all in ``SunlineCore``; this is screen assembly.
enum MapMath {
    static func averageDepressionDegrees(altitudeInMeters: Double) -> Double {
        let geometric = GeometricHorizonDepression().depressionDegrees(
            altitudeInMeters: altitudeInMeters)
        let refracted = RefractedHorizonDepression().depressionDegrees(
            altitudeInMeters: altitudeInMeters)
        return (geometric + refracted) / 2
    }

    /// Great-circle angular distance in degrees (geodetic latitude as spherical angle,
    /// matching the projection), via haversine.
    static func angularDistanceDegrees(_ a: Coordinate, _ b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h =
            sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * atan2(h.squareRoot(), (1 - h).squareRoot()) * 180 / .pi
    }

    static func addClosed(_ points: [ProjectedPoint], to path: inout Path, layout: MapLayout) {
        guard let first = points.first else { return }
        path.move(to: layout.point(first))
        for point in points.dropFirst() { path.addLine(to: layout.point(point)) }
        path.closeSubpath()
    }

    static func addOpen(_ points: [ProjectedPoint], to path: inout Path, layout: MapLayout) {
        guard let first = points.first else { return }
        path.move(to: layout.point(first))
        for point in points.dropFirst() { path.addLine(to: layout.point(point)) }
    }

    /// Whether the disc origin (0, 0) — the projection centre — lies inside `polygon`,
    /// by an even–odd ray cast along +x. Used to read back which side of the terminator a
    /// clipped cap encloses.
    static func enclosesOrigin(_ polygon: [ProjectedPoint]) -> Bool {
        var inside = false
        var previous = polygon.count - 1
        for current in polygon.indices {
            let a = polygon[current]
            let b = polygon[previous]
            if (a.y > 0) != (b.y > 0) {
                let crossingX = a.x + (0 - a.y) / (b.y - a.y) * (b.x - a.x)
                if crossingX > 0 { inside.toggle() }
            }
            previous = current
        }
        return inside
    }
}
