import SunlineCore
import SwiftUI

/// An offline orthographic globe of the flight: land, the great-circle route, the
/// solar-event markers, and — following the scrubbed instant — the day/night
/// terminator and the aircraft's position.
///
/// The projection centre is the route's midpoint and never moves, so the expensive
/// work (projecting thousands of coastline vertices, the route, the markers) is done
/// once into a cached ``MapScene`` and only rebuilt when the report changes. Every
/// frame while scrubbing recomputes just the terminator and the aircraft dot — a few
/// hundred points — which is what keeps the sweep smooth. The per-frame cost is
/// measured once on appear and surfaced in the diagnostics panel.
struct RouteMapView: View {
    let plan: FlightPlan
    let report: SolarEventReport
    /// The observable model, read only for `selectedTime` (the scrub position) and
    /// written only to record the measured per-frame cost.
    let model: FlightReportModel

    /// Land is the same for every flight, so it is loaded once for the whole app.
    private static let land = LandGeometry.bundled()

    @State private var scene: MapScene?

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
        }
        .frame(height: 340)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .onChange(of: report, initial: true) { _, _ in
            scene = MapScene.build(plan: plan, report: report, land: Self.land)
            measureFrameCost()
        }
    }

    private var accessibilityLabel: String {
        "Route globe from \(plan.departure?.identifier ?? "departure") to "
            + "\(plan.arrival?.identifier ?? "arrival"), with the day/night terminator and "
            + "the aircraft at the selected time."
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

        // Land, muted.
        var land = Path()
        for run in scene.land { MapMath.addClosed(run, to: &land, layout: layout) }
        globe.fill(land, with: .color(Self.landColor))

        // Day/night for the scrubbed instant.
        let frame = scene.frameGeometry(at: instant, plan: plan)
        if let night = frame.nightCap {
            var path = Path()
            MapMath.addClosed(night, to: &path, layout: layout)
            globe.fill(path, with: .color(Self.nightColor))
        }
        if let day = frame.dayCap {
            var path = Path()
            MapMath.addClosed(day, to: &path, layout: layout)
            globe.fill(path, with: .style(.tint.opacity(0.28)))
        }
        if frame.terminator.count >= 2 {
            var path = Path()
            MapMath.addOpen(frame.terminator, to: &path, layout: layout)
            globe.stroke(path, with: .color(.primary.opacity(0.30)), lineWidth: 1)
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
            Circle()
                .fill(.tint)
                .frame(width: aircraftSize, height: aircraftSize)
                .overlay(Circle().stroke(.background, lineWidth: 2))
                .position(layout.point(projected))
                .allowsHitTesting(false)
        }
    }

    // MARK: - Frame-cost measurement

    /// Measure the per-frame scrub work (terminator + aircraft geometry) once and hand
    /// it to the model for the diagnostics panel, so the "is it smooth?" question is
    /// answered with a number rather than a claim.
    private func measureFrameCost() {
        guard let scene else { return }
        let start = plan.startTime
        let total = max(1, plan.endTime.timeIntervalSince(start))
        let iterations = 300
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for index in 0..<iterations {
                let instant = start.addingTimeInterval(total * Double(index) / Double(iterations))
                _ = scene.frameGeometry(at: instant, plan: plan)
                _ = plan.state(at: instant)?.coordinate
            }
        }
        let (seconds, atto) = elapsed.components
        let microsecondsEach =
            (Double(seconds) * 1_000_000 + Double(atto) * 1e-12) / Double(iterations)
        model.mapScrubMicroseconds = microsecondsEach
    }

    // MARK: - Palette (semantic, correct in light and dark with no separate work)

    /// Neutral base tones. Night is left as this base and the day side is warmed with
    /// the app tint — the same day-over-night metaphor the timeline band uses — so the
    /// map needs no per-theme colours.
    private static let oceanColor = Color(.systemGray5)
    private static let landColor = Color(.systemGray3)
    /// A translucent indigo that shades the night cap over either base, deepening the
    /// contrast the warm day tint provides so night reads clearly in dark mode too.
    private static let nightColor = Color(red: 0.09, green: 0.11, blue: 0.28).opacity(0.42)
}

// MARK: - Cached, projection-invariant scene

/// Everything on the globe that does not move as time is scrubbed — land, route and
/// event markers — projected once into unit-disc coordinates (`x` east, `y` north,
/// radius 1 at the rim). The terminator and aircraft are computed per frame from
/// ``frameGeometry(at:plan:)``.
struct MapScene {
    let projection: OrthographicProjection
    /// Coastline outlines, each a run of on-screen vertices (far-side points dropped).
    let land: [[ProjectedPoint]]
    /// The interpolated flight path, split into runs by visibility and gap state.
    let route: [RouteSegment]
    /// Event and near-miss markers at their projected coordinates.
    let markers: [EventMarker]

    private static let terminatorSampleCount = 180
    private static let routeSampleCount = 256

    static func build(plan: FlightPlan, report: SolarEventReport, land: LandGeometry) -> MapScene {
        let geodesy = SphericalGeodesy()
        let center = routeCenter(plan: plan, geodesy: geodesy)
        let projection = OrthographicProjection(center: center)

        return MapScene(
            projection: projection,
            land: projectLand(land, with: projection),
            route: projectRoute(plan: plan, projection: projection, geodesy: geodesy),
            markers: projectMarkers(report: report, projection: projection)
        )
    }

    /// The terminator ring, the day/night caps, and the aircraft position for `instant`
    /// — the only geometry that changes as time is scrubbed. Returned in unit-disc
    /// coordinates so the renderer only has to scale, and the cost can be measured
    /// independently of drawing.
    func frameGeometry(at instant: Date, plan: FlightPlan) -> FrameGeometry {
        let subsolar = SolarEphemeris.subsolarPoint(on: instant)
        let altitude = plan.state(at: instant)?.altitudeInMeters ?? 0
        let depression = MapMath.averageDepressionDegrees(altitudeInMeters: altitude)
        let radiusDegrees = 90.0 + depression

        let ring = SphericalCircle.points(
            around: subsolar, angularRadiusDegrees: radiusDegrees,
            count: Self.terminatorSampleCount
        ).map { projection.project($0) }

        let centerToSubsolar = MapMath.angularDistanceDegrees(projection.center, subsolar)
        let dayInside = centerToSubsolar <= radiusDegrees
        let antisubsolar = MapMath.antipode(subsolar)

        return FrameGeometry(
            dayCap: MapMath.capPolygon(
                ring: ring, capCenter: subsolar, projectionCenter: projection.center,
                centerInside: dayInside),
            nightCap: MapMath.capPolygon(
                ring: ring, capCenter: antisubsolar, projectionCenter: projection.center,
                centerInside: !dayInside),
            terminator: MapMath.visibleRun(ring)
        )
    }

    // MARK: - Projection of the static layers

    private static func routeCenter(plan: FlightPlan, geodesy: some Geodesy) -> Coordinate {
        if let departure = plan.departure?.coordinate, let arrival = plan.arrival?.coordinate {
            return geodesy.interpolate(from: departure, to: arrival, fraction: 0.5)
        }
        return plan.departure?.coordinate ?? Coordinate(latitude: 0, longitude: 0)
    }

    private static func projectLand(_ land: LandGeometry, with projection: OrthographicProjection)
        -> [[ProjectedPoint]]
    {
        var runs: [[ProjectedPoint]] = []
        for ring in land.rings {
            var run: [ProjectedPoint] = []
            for coordinate in ring {
                if let point = projection.project(coordinate) {
                    run.append(point)
                } else {
                    if run.count >= 2 { runs.append(run) }
                    run = []
                }
            }
            if run.count >= 2 { runs.append(run) }
        }
        return runs
    }

    private static func projectRoute(
        plan: FlightPlan, projection: OrthographicProjection, geodesy: some Geodesy
    ) -> [RouteSegment] {
        var segments: [RouteSegment] = []
        var current: [ProjectedPoint] = []
        var currentIsGap = false

        func flush() {
            if current.count >= 2 {
                segments.append(RouteSegment(points: current, isGap: currentIsGap))
            }
            current = []
        }

        let start = plan.startTime
        let total = max(1, plan.endTime.timeIntervalSince(start))
        for index in 0...routeSampleCount {
            let instant = start.addingTimeInterval(total * Double(index) / Double(routeSampleCount))
            guard let state = plan.state(at: instant, using: geodesy),
                let point = projection.project(state.coordinate)
            else {
                flush()
                continue
            }
            let isGap = state.unresolvedGapID != nil
            if current.isEmpty {
                currentIsGap = isGap
            } else if isGap != currentIsGap {
                // Repeat the boundary point so the solid and dashed runs meet.
                let boundary = current.last!
                flush()
                current = [boundary]
                currentIsGap = isGap
            }
            current.append(point)
        }
        flush()
        return segments
    }

    private static func projectMarkers(
        report: SolarEventReport, projection: OrthographicProjection
    ) -> [EventMarker] {
        var markers: [EventMarker] = []
        for event in report.events {
            guard let point = projection.project(event.coordinate) else { continue }
            markers.append(
                EventMarker(
                    id: event.id, point: point,
                    symbol: event.kind == .sunrise ? "sunrise.fill" : "sunset.fill",
                    isNearMiss: false))
        }
        for nearMiss in report.nearMisses {
            guard let point = projection.project(nearMiss.coordinate) else { continue }
            markers.append(
                EventMarker(
                    id: nearMiss.id, point: point, symbol: "sun.horizon.fill", isNearMiss: true))
        }
        return markers
    }
}

/// The per-frame geometry: unit-disc caps, terminator polyline, and the aircraft dot
/// is derived separately in the view.
struct FrameGeometry {
    let dayCap: [ProjectedPoint]?
    let nightCap: [ProjectedPoint]?
    let terminator: [ProjectedPoint]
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

// MARK: - Rendering geometry (screen-space assembly of the cached scene)

/// Pure 2-D helpers for turning projected coordinates into fillable/strokable paths,
/// including the terminator's night/day cap, whose boundary is the visible arc of the
/// terminator closed along the globe's rim on the correct side. No astronomy or
/// geodesy lives here — that is all in ``SunlineCore``; this is screen assembly.
enum MapMath {
    static func averageDepressionDegrees(altitudeInMeters: Double) -> Double {
        let geometric = GeometricHorizonDepression().depressionDegrees(
            altitudeInMeters: altitudeInMeters)
        let refracted = RefractedHorizonDepression().depressionDegrees(
            altitudeInMeters: altitudeInMeters)
        return (geometric + refracted) / 2
    }

    static func antipode(_ c: Coordinate) -> Coordinate {
        Coordinate(
            latitude: -c.latitude,
            longitude: c.longitude > 0 ? c.longitude - 180 : c.longitude + 180)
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

    /// The single contiguous run of visible (non-`nil`) points in a projected ring,
    /// unwrapped across the cyclic gap. Empty if none are visible.
    static func visibleRun(_ ring: [ProjectedPoint?]) -> [ProjectedPoint] {
        let n = ring.count
        guard n > 0 else { return [] }
        let visibleCount = ring.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
        guard visibleCount > 0 else { return [] }
        if visibleCount == n { return ring.compactMap { $0 } }
        // Start at a culled → visible transition, so the whole contiguous visible arc
        // is collected even when the culled span is long and wraps past index 0.
        guard
            let boundary = (0..<n).first(where: { ring[$0] == nil && ring[($0 + 1) % n] != nil })
        else { return ring.compactMap { $0 } }
        var run: [ProjectedPoint] = []
        var index = (boundary + 1) % n
        while let point = ring[index] {
            run.append(point)
            index = (index + 1) % n
        }
        return run
    }

    /// The filled polygon of the cap on `capCenter`'s side of the terminator, in
    /// unit-disc coordinates: the visible terminator arc, its ends pushed to the rim,
    /// then closed along the rim on the `capCenter` side. Returns the whole disc when
    /// the cap swallows it, or `nil` when the cap is not visible at all.
    static func capPolygon(
        ring: [ProjectedPoint?], capCenter: Coordinate, projectionCenter: Coordinate,
        centerInside: Bool
    ) -> [ProjectedPoint]? {
        let run = visibleRun(ring)
        guard run.count >= 2 else { return centerInside ? discPolygon() : nil }
        // A terminator that never touches the rim (fully visible) means the whole disc
        // is one cap; fill it when this is that cap.
        if run.count == ring.count { return centerInside ? discPolygon() : nil }

        let start = onRim(run.first!)
        let end = onRim(run.last!)
        var polygon: [ProjectedPoint] = [start]
        polygon.append(contentsOf: run)
        polygon.append(end)

        let target = rimAngle(from: projectionCenter, to: capCenter)
        polygon.append(
            contentsOf: rimArc(
                fromAngle: atan2(end.y, end.x), toAngle: atan2(start.y, start.x), through: target))
        return polygon
    }

    // MARK: - Path assembly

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

    // MARK: - Rim helpers (unit disc)

    private static func onRim(_ p: ProjectedPoint) -> ProjectedPoint {
        let length = p.radius
        guard length > 1e-9 else { return ProjectedPoint(x: 1, y: 0) }
        return ProjectedPoint(x: p.x / length, y: p.y / length)
    }

    /// The screen-space angle (atan2) of the direction from `from` toward `to`, using
    /// the plain-spherical initial bearing so it is defined even when `to` is culled.
    private static func rimAngle(from: Coordinate, to: Coordinate) -> Double {
        let lat1 = from.latitude * .pi / 180
        let lat2 = to.latitude * .pi / 180
        let dLon = (to.longitude - from.longitude) * .pi / 180
        let bearing = atan2(
            sin(dLon) * cos(lat2),
            cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon))
        // Bearing is 0 = north, clockwise; the disc has x east, y north.
        return atan2(cos(bearing), sin(bearing))
    }

    /// Points along the unit rim from angle `a` to angle `b`, taking whichever
    /// direction passes through `target`. Endpoints are excluded (already placed).
    private static func rimArc(
        fromAngle a: Double, toAngle b: Double, through target: Double, count: Int = 48
    ) -> [ProjectedPoint] {
        func normalized(_ x: Double) -> Double {
            var v = x.truncatingRemainder(dividingBy: 2 * .pi)
            if v < 0 { v += 2 * .pi }
            return v
        }
        let counterClockwise = normalized(b - a)
        let sweep =
            normalized(target - a) <= counterClockwise
            ? counterClockwise : counterClockwise - 2 * .pi
        var points: [ProjectedPoint] = []
        for index in 1..<count {
            let angle = a + sweep * Double(index) / Double(count)
            points.append(ProjectedPoint(x: cos(angle), y: sin(angle)))
        }
        return points
    }

    private static func discPolygon(count: Int = 96) -> [ProjectedPoint] {
        (0..<count).map { index in
            let angle = 2 * .pi * Double(index) / Double(count)
            return ProjectedPoint(x: cos(angle), y: sin(angle))
        }
    }
}
