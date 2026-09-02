import SunlineCore
import SwiftUI

/// The flight page's **preview** of the route globe: land, the great-circle route, the
/// solar-event markers, and — following the scrubbed instant — the day/night terminator
/// and the aircraft's position.
///
/// This preview is **live** — the terminator and aircraft follow the timeline scrub, the
/// app's best moment — and it rotates: a drag whose **opening** movement is predominantly
/// horizontal grabs the globe and thereafter rotates it freely in **both** axes (longitude
/// and latitude), while a drag that opens predominantly vertical falls through untouched to
/// the enclosing ScrollView, so the flight page still scrolls from anywhere over the globe.
/// Only the *opening* direction is arbitrated. That arbitration is a UIKit
/// ``RouteGlobeGestureOverlay`` rather than a SwiftUI gesture — SwiftUI's `DragGesture`
/// recognises simultaneously with the ScrollView's pan and so cannot rotate on the vertical
/// axis without also scrolling the page (see that type). A single tap opens
/// ``FullScreenMapView`` (pinch-zoom lives there); a double tap resets to the route midpoint.
///
/// The preview's rotation is its own state and does **not** leak to full-screen, which always
/// opens at the route-midpoint centre — predictable beats clever. The two views **share one**
/// ``MapSource`` (built here, handed across): both draw the same 50m coastline, so there is
/// nothing to build twice.
///
/// The map's **performance benchmark** (scrub, rotate-mean, rotate-worst) is not run here: it
/// moved off the open path into ``FlightReportModel/measureMapPerformanceIfNeeded()``,
/// triggered lazily and off the main actor when the crew opens the diagnostic disclosure, so
/// opening a flight never waits on it.
struct RouteMapView: View {
    let plan: FlightPlan
    let report: SolarEventReport
    /// The observable model, read only for `selectedTime` (the scrub position).
    let model: FlightReportModel

    /// Land is the same for every flight, so it is decoded once for the whole app.
    static let land = LandGeometry.shared

    /// Centre-independent source geometry (coordinates), rebuilt only when the report
    /// changes. Projected into `scene` per centre as the preview is rotated, and handed to
    /// the full-screen view unchanged.
    @State private var source: MapSource?
    /// The scene projected for the current ``center``. Reprojected on a rotation drag and on a
    /// rotation reset; otherwise only re-scrubbed (terminator + aircraft) each frame.
    @State private var scene: MapScene?
    /// The preview's projection centre. Starts at the route midpoint; a rotation drag moves it
    /// in both axes, a double-tap resets it. `nil` until the source is built.
    @State private var center: Coordinate?
    /// The centre a drag began from, so the whole drag measures from one anchor.
    @State private var dragAnchor: Coordinate?
    /// Whether the full-screen view is showing.
    @State private var showingFullScreen = false

    var body: some View {
        GeometryReader { geo in
            let layout = MapLayout(size: geo.size)
            ZStack {
                if let scene {
                    GlobeCanvas(
                        plan: plan, scene: scene, instant: model.selectedTime, layout: layout,
                        terminatorSamples: MapScene.terminatorSampleCount)
                } else {
                    loadingPlaceholder
                }
                expandAffordance
                // All touch handling for the globe: a horizontal-opening drag rotates (both
                // axes) exclusively of the page scroll; a vertical-opening drag falls through
                // to the ScrollView; a single tap opens full-screen, a double tap resets. See
                // ``RouteGlobeGestureOverlay`` for why this is a UIKit recogniser, not SwiftUI.
                RouteGlobeGestureOverlay(
                    onRotate: { applyRotation($0, radius: layout.radius) },
                    onRotateEnd: { dragAnchor = nil },
                    onTap: { showingFullScreen = true },
                    onDoubleTap: { resetRotation() }
                )
            }
        }
        .frame(height: 340)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(
            "Drag to rotate. Double-tap to reset. Tap to open the full-screen map."
        )
        // Build off the first paint: the rest of the page renders immediately with a
        // spinner in the map slot, then the projected globe swaps in. Re-runs when the
        // report changes (a takeoff re-anchor or a waypoint edit).
        .task(id: report) { rebuildSource() }
        .fullScreenCover(isPresented: $showingFullScreen) {
            // Both views draw the same 50m coastline, so the preview's already-built source is
            // handed straight across rather than rebuilt. Full-screen opens at the source's
            // route-midpoint centre, so the preview's rotation never leaks into it.
            if let source {
                FullScreenMapView(plan: plan, report: report, model: model, source: source)
            }
        }
    }

    /// The map slot while the projected scene is still being built — a quiet spinner rather
    /// than a blank rectangle, so even a fast load never reads as broken.
    private var loadingPlaceholder: some View {
        ProgressView()
            .controlSize(.large)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    // MARK: - Rotation

    /// Apply a rotation drag's cumulative `translation` (points) to the globe centre, in
    /// **both** axes. The gesture overlay only calls this for a horizontal-opening drag (a
    /// vertical one scrolls the page instead), so once it starts the whole drag rotates —
    /// longitude-only motion on a route-centred globe would just track the parallel, which
    /// reads as constrained. `radius` is the disc radius, so the gain matches full-screen:
    /// ~90° per disc-radius of travel, latitude clamped short of the poles.
    private func applyRotation(_ translation: CGSize, radius: CGFloat) {
        // The whole drag measures from the centre it began at, captured on the first frame.
        let base = dragAnchor ?? center ?? source?.defaultCenter
        guard let anchor = base, let source else { return }
        if dragAnchor == nil { dragAnchor = anchor }

        let gain = 90.0
        let scale = Double(max(1, radius))
        let deltaLongitude = -Double(translation.width) / scale * gain
        let deltaLatitude = Double(translation.height) / scale * gain
        let rotated = Coordinate(
            latitude: min(89, max(-89, anchor.latitude + deltaLatitude)),
            longitude: MapSource.wrapLongitude(anchor.longitude + deltaLongitude))
        center = rotated
        scene = source.scene(center: rotated)
    }

    private func resetRotation() {
        guard let source else { return }
        center = source.defaultCenter
        scene = source.scene(center: source.defaultCenter)
    }

    /// A quiet corner glyph so the live-but-still preview doesn't read as inert: it says
    /// "there is more here" without competing with the globe.
    private var expandAffordance: some View {
        VStack {
            HStack {
                Spacer()
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(.background.opacity(0.7), in: Circle())
                    .padding(8)
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var accessibilityLabel: String {
        "Route globe from \(plan.departure?.identifier ?? "departure") to "
            + "\(plan.arrival?.identifier ?? "arrival"), with the day/night terminator and "
            + "the aircraft at the selected time."
    }

    // MARK: - Scene lifecycle

    private func rebuildSource() {
        let built = MapSource.build(plan: plan, report: report, land: Self.land)
        source = built
        center = built.defaultCenter
        scene = built.scene(center: built.defaultCenter)
        dragAnchor = nil
        // The performance benchmark deliberately does NOT run here — 120 reprojections is
        // work no flight-open should wait on. It runs lazily off the main actor when the
        // diagnostic disclosure is opened (see FlightReportModel).
    }
}

// MARK: - Shared globe rendering

/// The globe drawn for one ``MapScene`` and one instant — land, day/night terminator,
/// route, event markers and the aircraft. Shared verbatim by the flight-page preview and
/// the full-screen view, so the two can never render the globe differently; only their
/// gestures, zoom and chrome differ.
///
/// `terminatorSamples` scales the day/night boundary's point count with zoom: 180 points
/// span the whole disc at 1×, but a 6× view sees only ~1/6 of that arc, so the caller
/// raises the count to keep the terminator smooth where it is magnified (it is one small
/// circle — a few hundred extra points cost nothing next to the coastline).
struct GlobeCanvas: View {
    let plan: FlightPlan
    let scene: MapScene
    let instant: Date
    let layout: MapLayout
    let terminatorSamples: Int

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var markerSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var aircraftSize: CGFloat = 13

    var body: some View {
        ZStack {
            Canvas { context, _ in draw(into: &context) }
            eventMarkers
            aircraft
        }
    }

    // MARK: - Canvas layers

    private func draw(into context: inout GraphicsContext) {
        let disc = Path(ellipseIn: layout.discRect)

        // Ocean base, then everything clipped to the globe's edge. Zoomed in, the disc is
        // larger than the screen and this clip lands off-screen; the view's own bounds do
        // the visible clipping, and the rim-closed coastline/terminator geometry that sits
        // out near radius 1 stays off-screen — no stray chords appear in the viewport.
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
        let frame = scene.frameGeometry(
            at: instant, plan: plan, terminatorSamples: terminatorSamples)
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

        // A hairline rim so the globe reads as a sphere in both themes. Off-screen when
        // zoomed, which is correct — a magnified globe has no visible edge.
        context.stroke(disc, with: .color(.primary.opacity(0.12)), lineWidth: 1)
    }

    private var eventMarkers: some View {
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

    @ViewBuilder private var aircraft: some View {
        if let state = plan.state(at: instant),
            let projected = scene.projection.project(state.coordinate)
        {
            // The `airplane` glyph's nose points east; rotate it to the aircraft's
            // heading *as it reads on screen*, computed from the projected displacement so
            // the globe's foreshortening near the limb is accounted for automatically.
            Image(systemName: "airplane")
                .font(.system(size: aircraftSize, weight: .black))
                .foregroundStyle(.tint)
                .rotationEffect(.radians(headingOnScreen()))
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
    private func headingOnScreen() -> Double {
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

    // MARK: - Palette (semantic; correct in light and dark)

    /// Neutral base tones that adapt to the theme on their own.
    static let oceanColor = Color(.systemGray5)
    static let landColor = Color(.systemGray3)
    /// A translucent indigo that shades the night cap over either base, deepening the
    /// contrast so night reads clearly in dark mode too.
    static let nightColor = Color(red: 0.09, green: 0.11, blue: 0.28).opacity(0.42)
    static let nightShading = GraphicsContext.Shading.color(nightColor)
    /// A warm amber for the day side in dark mode. The light-mode day is the app tint at
    /// low opacity — a cream over the pale base — but that same translucent tint over the
    /// near-black dark base reads as muddy olive, so dark mode paints an explicit warm
    /// tone that stays legibly sunlit.
    static let darkDayColor = Color(red: 0.85, green: 0.61, blue: 0.24).opacity(0.42)
    private var dayShading: GraphicsContext.Shading {
        colorScheme == .dark ? .color(Self.darkDayColor) : .style(.tint.opacity(0.28))
    }
}

// MARK: - Performance diagnostics

/// Measures the map's per-frame costs and records them on the model for the diagnostic
/// panel — so "is it smooth?" is answered with numbers, not a claim.
///
/// The decisive number is the **worst** rotation frame over a *sustained* drag, not one
/// reprojection or an average: 60 fps means *every* frame lands under 16.7 ms, and a
/// single dropped frame is a visible hitch. See ``LandGeometry/mapResolution`` for the
/// one-line fallback keyed to this figure.
///
/// **This is a benchmark, not render work** — 120 full scene reprojections plus 300 scrub
/// frames, on the order of ~200 ms of work even in a Release build (far more under `-Onone`).
/// A single 50m frame is cheap on device (~1.6 ms Release), but 120 of them back to back is
/// not something a flight-open should wait on. It therefore never runs on the open path: it
/// is triggered lazily, off the main actor, only when the crew opens the diagnostic
/// disclosure (see ``FlightReportModel/measureMapPerformanceIfNeeded()``). Keeping it out of
/// `rebuildSource` is what makes opening a flight instant.
enum MapPerformance {
    /// The measured per-frame costs, in microseconds.
    struct Result {
        var scrubMicroseconds: Double
        var rotateMeanMicroseconds: Double
        var rotateWorstMicroseconds: Double
    }

    /// Run the full benchmark and return the numbers. It **yields between rotation frames**
    /// so that, although it runs on the main actor (the map geometry is main-actor-isolated
    /// in this target), it never blocks the UI for more than one frame at a time. Each
    /// timed reprojection is still a single uninterrupted measurement, so the numbers are
    /// unaffected by the yields. Called only from the diagnostic disclosure, never on open.
    static func compute(source: MapSource, plan: FlightPlan) async -> Result {
        let scrub = scrubCost(source: source, plan: plan)
        let rotate = await rotateCost(source: source)
        return Result(
            scrubMicroseconds: scrub,
            rotateMeanMicroseconds: rotate.mean,
            rotateWorstMicroseconds: rotate.worst)
    }

    /// One scrub frame: the terminator + aircraft geometry, with the centre (and so the
    /// projected land) unchanged — a few hundred points, whatever the coastline resolution.
    private static func scrubCost(source: MapSource, plan: FlightPlan) -> Double {
        let scene = source.scene(center: source.defaultCenter)
        let start = plan.startTime
        let total = max(1, plan.endTime.timeIntervalSince(start))
        let iterations = 300
        let elapsed = ContinuousClock().measure {
            for index in 0..<iterations {
                let instant = start.addingTimeInterval(total * Double(index) / Double(iterations))
                _ = scene.frameGeometry(
                    at: instant, plan: plan, terminatorSamples: MapScene.terminatorSampleCount)
                _ = plan.state(at: instant)?.coordinate
            }
        }
        return microseconds(elapsed, over: iterations)
    }

    /// A sustained rotation drag: ~2 s of continuous dragging, stepping the centre along a
    /// smooth sweeping path (like a finger spinning the globe) and reprojecting the whole
    /// scene each frame. Returns the mean and — the number that matters — the worst single
    /// frame, since one frame over 16.7 ms is a dropped frame at 60 Hz.
    private static func rotateCost(source: MapSource) async -> (mean: Double, worst: Double) {
        let frames = 120  // ~2 s at 60 fps
        let base = source.defaultCenter
        let clock = ContinuousClock()
        var worst = 0.0
        var total = 0.0
        for index in 0..<frames {
            // Sweep 1.6°/frame in longitude (≈ a brisk drag across the disc) while the
            // latitude oscillates, so the path crosses oceans and continents alike and the
            // worst frame reflects a real full-of-land view, not a lucky empty one.
            let longitude = MapSource.wrapLongitude(base.longitude + Double(index) * 1.6)
            let latitude = min(80, max(-80, base.latitude + sin(Double(index) * 0.05) * 25))
            let centre = Coordinate(latitude: latitude, longitude: longitude)
            let elapsed = clock.measure { _ = source.scene(center: centre) }
            let us = microseconds(elapsed, over: 1)
            worst = max(worst, us)
            total += us
            // Give the run loop a breath between reprojections so a several-second 50m
            // benchmark on device never presents as a frozen screen. The measurement above
            // is already captured, so yielding here does not perturb it.
            await Task.yield()
        }
        return (total / Double(frames), worst)
    }

    static func microseconds(_ duration: Duration, over iterations: Int) -> Double {
        let (seconds, atto) = duration.components
        return (Double(seconds) * 1_000_000 + Double(atto) * 1e-12) / Double(iterations)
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

    /// Wrap a longitude back into `-180...180`, used wherever a rotation accumulates past
    /// the antimeridian (the live drag and the diagnostic's simulated sweep).
    static func wrapLongitude(_ value: Double) -> Double {
        let wrapped = (value + 540).truncatingRemainder(dividingBy: 360)
        return (wrapped < 0 ? wrapped + 360 : wrapped) - 180
    }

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

    /// The terminator's point count at 1× — 180 points (2° spacing) span the whole disc
    /// smoothly. The full-screen view scales this up with zoom (see ``terminatorSamples``).
    static let terminatorSampleCount = 180

    /// The terminator point count for a given zoom: keep ~180 points across the *visible*
    /// arc, so a magnified terminator stays a smooth curve rather than a visible polygon.
    /// Capped so an extreme zoom can't run away, though the cost is negligible either way
    /// (one small circle, clipped like any ring).
    static func terminatorSamples(forZoom zoom: CGFloat) -> Int {
        min(2160, Int((Double(zoom) * Double(terminatorSampleCount)).rounded()))
    }

    /// The day/night cap for `instant` — the only geometry that changes as time is
    /// scrubbed. Which physical side the cap is depends only on the Sun and the instant,
    /// never on the viewing centre, so rotating the globe cannot swap day for night.
    ///
    /// `terminatorSamples` is the small circle's point count, raised with zoom so the
    /// magnified boundary stays smooth.
    func frameGeometry(at instant: Date, plan: FlightPlan, terminatorSamples: Int) -> FrameGeometry
    {
        let subsolar = SolarEphemeris.subsolarPoint(on: instant)
        let altitude = plan.state(at: instant)?.altitudeInMeters ?? 0
        let depression = MapMath.averageDepressionDegrees(altitudeInMeters: altitude)
        let radiusDegrees = 90.0 + depression

        let ring = SphericalCircle.points(
            around: subsolar, angularRadiusDegrees: radiusDegrees, count: terminatorSamples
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

    init(size: CGSize, zoom: CGFloat = 1) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = min(size.width, size.height) / 2 * 0.97 * zoom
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
