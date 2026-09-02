import SunlineCore
import SwiftUI

/// The full-screen route globe — the screen where viewing the flight becomes
/// manipulating it. The flight-page preview is deliberately inert so the page can scroll;
/// here the globe gets its gestures back, large:
///
///   * **Drag to rotate**, which is also panning — moving the centre of an orthographic
///     projection is the same operation. The latitude clamp of the old inline globe is
///     kept, so the poles never flip.
///   * **Pinch to zoom**, 1×–6×. 1× is the whole hemisphere filling the frame (below it is
///     empty margin, no value); 6× is where the 50m coastline's own vertex spacing starts
///     to show — the terminator, the other thing that would facet, is re-sampled with zoom
///     so it stays smooth (see ``MapScene/terminatorSamples(forZoom:)``).
///   * **Double-tap** resets rotation *and* zoom to the route midpoint at 1×.
///   * **The timeline scrubber**, carried over so the terminator sweep — the app's best
///     moment — is available here too, now on a large globe.
///
/// Exit is **Done** only: a swipe-to-dismiss would be a downward drag, which fights the
/// vertical component of rotate/pan, so it is deliberately omitted.
///
/// Its projection state is entirely its own (`center`, `zoom`), initialised fresh on each
/// presentation from the ``MapSource`` the preview built and handed in (both views draw the
/// same 50m coastline), so nothing leaks back to the preview.
/// Rotation reprojects the scene; zoom only rescales the layout (it never reprojects), so
/// pinching is free at any coastline resolution.
struct FullScreenMapView: View {
    let plan: FlightPlan
    let report: SolarEventReport
    let model: FlightReportModel
    /// Centre-independent geometry, built once by the preview and handed in so the
    /// full-screen view need not resample the route or reload the land.
    let source: MapSource

    @Environment(\.dismiss) private var dismiss

    /// The projection centre; starts at the route midpoint, moved by drag/pan.
    @State private var center: Coordinate
    /// The centre a drag began from, so the whole drag measures from one anchor.
    @State private var dragAnchor: Coordinate?
    /// The current zoom, and the zoom a pinch began from.
    @State private var zoom: CGFloat = 1
    @State private var zoomAnchor: CGFloat?
    /// The scene projected for `center`, recomputed only when the centre moves.
    @State private var scene: MapScene

    private static let minZoom: CGFloat = 1
    private static let maxZoom: CGFloat = 6

    init(plan: FlightPlan, report: SolarEventReport, model: FlightReportModel, source: MapSource) {
        self.plan = plan
        self.report = report
        self.model = model
        self.source = source
        _center = State(initialValue: source.defaultCenter)
        _scene = State(initialValue: source.scene(center: source.defaultCenter))
    }

    var body: some View {
        ZStack {
            // An opaque ground: the cover sits over the flight page, and the globe's ocean
            // does not fill the corners at 1×.
            Color(.systemBackground).ignoresSafeArea()

            GeometryReader { geo in
                let layout = MapLayout(size: geo.size, zoom: zoom)
                GlobeCanvas(
                    plan: plan, scene: scene, instant: model.selectedTime, layout: layout,
                    terminatorSamples: MapScene.terminatorSamples(forZoom: zoom)
                )
                .contentShape(Rectangle())
                .gesture(rotationGesture(radius: layout.radius).simultaneously(with: zoomGesture))
                .onTapGesture(count: 2) { reset() }
            }
            .ignoresSafeArea()

            chrome
        }
        .accessibilityElement()
        .accessibilityLabel(
            "Full-screen route globe from \(plan.departure?.identifier ?? "departure") to "
                + "\(plan.arrival?.identifier ?? "arrival"). Drag to rotate, pinch to zoom, "
                + "double-tap to reset."
        )
        .onChange(of: center) { _, _ in scene = source.scene(center: center) }
        .statusBarHidden()
    }

    // MARK: - Chrome (Done + scrubber)

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.horizontal)
                    .padding(.top, 8)
            }

            Spacer()

            FlightTimelineView(
                startTime: plan.startTime,
                endTime: plan.endTime,
                profile: report.profile,
                events: report.events,
                nearMisses: report.nearMisses,
                departureID: plan.departure?.identifier ?? "DEP",
                arrivalID: plan.arrival?.identifier ?? "ARR",
                selectedTime: Binding(
                    get: { model.selectedTime }, set: { model.selectedTime = $0 })
            )
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Gestures

    /// Drag the globe to move the projection centre — horizontal rotates longitude,
    /// vertical rotates latitude, at ~90° per disc radius of travel. Because `radius` is
    /// the *zoomed* radius, the same finger movement rotates less when zoomed in, so
    /// panning a magnified globe feels one-to-one. Latitude clamps short of the poles.
    private func rotationGesture(radius: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let anchor = dragAnchor ?? center
                if dragAnchor == nil { dragAnchor = anchor }
                let gain = 90.0
                let scale = Double(max(1, radius))
                let deltaLongitude = -Double(value.translation.width) / scale * gain
                let deltaLatitude = Double(value.translation.height) / scale * gain
                center = Coordinate(
                    latitude: min(89, max(-89, anchor.latitude + deltaLatitude)),
                    longitude: MapSource.wrapLongitude(anchor.longitude + deltaLongitude))
            }
            .onEnded { _ in dragAnchor = nil }
    }

    /// Pinch to zoom between 1× and 6×, accumulating from the zoom the pinch began at.
    private var zoomGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .onChanged { value in
                let anchor = zoomAnchor ?? zoom
                if zoomAnchor == nil { zoomAnchor = anchor }
                zoom = min(Self.maxZoom, max(Self.minZoom, anchor * value.magnification))
            }
            .onEnded { _ in zoomAnchor = nil }
    }

    private func reset() {
        dragAnchor = nil
        zoomAnchor = nil
        withAnimation(.easeOut(duration: 0.25)) {
            zoom = 1
            center = source.defaultCenter
        }
    }
}
