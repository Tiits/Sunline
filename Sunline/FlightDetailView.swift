import SunlineCore
import SwiftUI

/// The flight screen: takeoff picker (with OFP time-base chips), the day/night
/// timeline band, the route map, one card per solar event, and the diagnostic report.
///
/// Owns its ``FlightReportModel``, rebuilt when the parent re-selects (via `.id`). Save
/// hands a snapshot up to the parent, which persists it and re-selects the saved record.
struct FlightDetailView: View {
    @State private var model: FlightReportModel
    @State private var showingDiagnostics = false
    @State private var observingEvent: SolarEvent?
    let onSave: (SavedFlight) -> Void
    /// Request deletion of this saved flight by id — the parent runs the confirmation.
    var onDelete: ((UUID) -> Void)? = nil

    private static let utc = TimeZone(identifier: "UTC")!

    init(
        context: FlightContext,
        onSave: @escaping (SavedFlight) -> Void,
        onDelete: ((UUID) -> Void)? = nil,
        reloadFromDisk: @escaping (UUID) -> SavedFlight? = { _ in nil }
    ) {
        _model = State(
            initialValue: FlightReportModel(
                context: context, persist: onSave, reloadFromDisk: reloadFromDisk))
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                takeoffSection

                waypointsButton

                if let plan = model.plan, let report = model.report {
                    RouteMapView(plan: plan, report: report, model: model)
                    timeline(plan: plan, report: report)
                    eventsSection(report: report, startTime: plan.startTime)
                    nearMissSection(report: report)
                    unmatchedObservationsSection
                }

                diagnostics
            }
            .padding()
        }
        .navigationTitle(FlightSummary.title(name: model.plan?.name, source: model.source))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: WaypointRoute.self) { route in
            switch route {
            case .list:
                WaypointListView(model: model)
            case .editor(let waypoint):
                WaypointEditorView(model: model, waypoint: waypoint)
            }
        }
        .toolbar {
            if model.canSave {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.save()
                    } label: {
                        Label("Save", systemImage: "square.and.arrow.down")
                    }
                }
            }
            if model.isSaved, let savedID = model.savedID {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        shareButton
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete(savedID)
                            } label: {
                                Label("Delete Flight…", systemImage: "trash")
                            }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(item: $observingEvent) { event in
            let existing = model.resolvedObservation(for: event.id)?.observation
            ObservationEntryView(
                kind: ObservationKind(event.kind),
                computedTime: event.time,
                startTime: model.plan?.startTime ?? event.time ?? .now,
                existing: existing,
                anchorSource: model.takeoffSource,
                currentTakeoff: model.takeoff,
                projectedComputedTime: { takeoff, near in
                    model.projectedEventTime(kind: event.kind, near: near, ifAnchoredAt: takeoff)
                },
                onCommit: { observedTime, note, newTakeoff in
                    model.recordObservation(
                        for: event, observedTime: observedTime, note: note,
                        existingObservationID: existing?.id, settingTakeoff: newTakeoff)
                },
                onDelete: existing.map { existing in { model.deleteObservation(id: existing.id) } }
            )
            .presentationDetents([.large])
        }
    }

    // MARK: - Share (export)

    /// Share this saved flight as its `SavedFlight` JSON through the standard share sheet —
    /// AirDrop, Mail, Files. The file is written under a recognisable name (flight number and
    /// date) the moment the menu opens; the transfer is byte-for-byte, the same bytes the
    /// library stores. Shown only for a saved flight, so there is always a finished record to
    /// share (an unsaved import has nothing on disk yet).
    @ViewBuilder private var shareButton: some View {
        if let snapshot = model.snapshot(),
            let url = try? FlightExport.writeTemporaryFile(for: snapshot)
        {
            ShareLink(item: url) {
                Label("Share Flight…", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: - Waypoints entry

    /// Opens the waypoint list — the crew's read-out of the imported plan against the
    /// paper, and the way in to editing a fix. Shown for every flight (the sample too);
    /// editing a sample previews live but is not saved, which the list itself says.
    @ViewBuilder private var waypointsButton: some View {
        if let plan = model.plan {
            NavigationLink(value: WaypointRoute.list) {
                HStack {
                    Label("Waypoints", systemImage: "list.bullet.rectangle")
                        .font(.headline)
                    Spacer()
                    Text("\(plan.waypoints.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("List and edit the flight's waypoints")
        }
    }

    // MARK: - Takeoff picker

    private var takeoffBinding: Binding<Date> {
        Binding(get: { model.takeoff }, set: { model.setTakeoff($0, source: .manual) })
    }

    /// The takeoff is always adjustable — including on a saved flight, where correcting
    /// for a departure slip is the point. On a saved flight the change persists
    /// immediately (see ``FlightReportModel/setTakeoff(_:source:)``).
    private var takeoffSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker(
                "Takeoff",
                selection: takeoffBinding,
                displayedComponents: [.date, .hourAndMinute]
            )
            .environment(\.timeZone, Self.utc)

            if !model.candidateTakeoffs.isEmpty {
                baseChips
            }

            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)

            // Re-anchoring a flight that already carries observations is allowed, but say
            // what it does: the computed times and deltas recalculate; observed times don't.
            if model.isSaved, !model.observations.isEmpty {
                Label(
                    "Adjusting the takeoff recomputes the event times and re-measures your "
                        + "observations against them. Your recorded observation times don't change.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var baseChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OFP time base — \(FlightSummary.takeoffSourceDescription(model.takeoffSource))")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(model.candidateTakeoffs) { candidate in
                    let source = TakeoffSource(base: candidate.base)
                    let selected = model.takeoffSource == source
                    Button {
                        model.setTakeoff(candidate.takeoff, source: source)
                    } label: {
                        VStack(spacing: 2) {
                            Text(baseName(candidate.base))
                                .font(.caption.weight(.semibold))
                            Text(FlightSummary.clock(candidate.takeoff))
                                .font(.caption2.monospacedDigit())
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? .accentColor : .secondary)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
        }
    }

    private var subtitle: String {
        let route = model.plan.map(FlightSummary.route) ?? ""
        return "\(route) · times in UTC (Z)"
    }

    private func baseName(_ base: OFPTimeBaseKind) -> String {
        switch base {
        case .scheduled: return "Scheduled"
        case .estimated: return "Estimated"
        case .atc: return "ATC"
        }
    }

    // MARK: - Timeline

    private func timeline(plan: FlightPlan, report: SolarEventReport) -> some View {
        FlightTimelineView(
            startTime: plan.startTime,
            endTime: plan.endTime,
            profile: report.profile,
            events: report.events,
            nearMisses: report.nearMisses,
            departureID: plan.departure?.identifier ?? "DEP",
            arrivalID: plan.arrival?.identifier ?? "ARR",
            selectedTime: $model.selectedTime
        )
    }

    // MARK: - Events

    @ViewBuilder private func eventsSection(report: SolarEventReport, startTime: Date) -> some View
    {
        if report.events.isEmpty {
            if report.nearMisses.isEmpty {
                ContentUnavailableView {
                    Label("No Sunrise or Sunset", systemImage: "moon.stars")
                } description: {
                    Text(
                        "The Sun neither rises nor sets along this route — a real answer, not a gap in the data."
                    )
                }
                .frame(maxWidth: .infinity)
            } else {
                Text("No sunrise or sunset crosses this route, but it grazed the horizon:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 14) {
                ForEach(report.events) { event in
                    let resolved = model.resolvedObservation(for: event.id)
                    EventCardView(
                        event: event,
                        startTime: startTime,
                        observation: resolved?.observation,
                        observationRebound: resolved?.binding == .rebound,
                        onRecord: model.canRecordObservations ? { observingEvent = event } : nil)
                }
            }
        }
    }

    // MARK: - Unmatched observations (kept, never dropped)

    @ViewBuilder private var unmatchedObservationsSection: some View {
        let unmatched = model.unmatchedObservations
        if !unmatched.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Unmatched observations", systemImage: "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(
                    "Recorded here, but the Sun no longer \(unmatched.count == 1 ? "crosses" : "cross") "
                        + "at these times after the takeoff change. Kept as data."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(unmatched) { observation in
                    UnmatchedObservationRow(observation: observation)
                        .contextMenu {
                            Button(role: .destructive) {
                                model.deleteObservation(id: observation.id)
                            } label: {
                                Label("Delete Observation", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    // MARK: - Near-misses (subordinate)

    @ViewBuilder private func nearMissSection(report: SolarEventReport) -> some View {
        if !report.nearMisses.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !report.events.isEmpty {
                    Text("Near-misses")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                ForEach(report.nearMisses) { nearMiss in
                    NearMissRow(nearMiss: nearMiss)
                }
            }
        }
    }

    // MARK: - Diagnostics

    private var diagnostics: some View {
        DisclosureGroup("Diagnostic report", isExpanded: $showingDiagnostics) {
            VStack(alignment: .leading, spacing: 8) {
                if let importMilliseconds = model.importMilliseconds {
                    Text(
                        "Imported in \(importMilliseconds, format: .number.precision(.fractionLength(1))) ms"
                    )
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Text(
                    "Computed in \(model.computeMilliseconds, format: .number.precision(.fractionLength(2))) ms"
                )
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

                mapPerformanceRow

                if let matches = model.reloadMatchesStored() {
                    Label(
                        matches
                            ? "Recompute reproduces the saved report, byte for byte"
                            : "Recompute DIFFERS from the saved report — investigate",
                        systemImage: matches ? "checkmark.seal" : "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(matches ? Color.secondary : Color.red)
                }

                if let source = model.source {
                    sourceSummary(source)
                }

                Text(diagnosticText)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 4)
        }
        .font(.subheadline)
        .tint(.secondary)
        // The map render-budget benchmark (120 reprojections) has no business running on
        // every flight-open, so it runs only when this panel is opened — lazily and off the
        // main actor (see the model).
        .onChange(of: showingDiagnostics) { _, shown in
            if shown { model.measureMapPerformanceIfNeeded() }
        }
    }

    /// Map render budget. The worst rotation frame is the number that matters: a value
    /// over 16.7 ms (one dropped frame at 60 Hz) on device is the trigger to fall back to
    /// the 110m coastline — see ``LandGeometry/mapResolution``. Read it on device, not the
    /// simulator (which runs near desktop speed).
    @ViewBuilder private var mapPerformanceRow: some View {
        if model.mapPerformanceMeasured {
            let worstMs = model.mapRotateWorstMicroseconds / 1000
            let overBudget = worstMs > 16.7
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "Map (\(LandGeometry.mapResolution)): scrub \(model.mapScrubMicroseconds / 1000, format: .number.precision(.fractionLength(2))) ms · rotate \(model.mapRotateMeanMicroseconds / 1000, format: .number.precision(.fractionLength(2))) ms"
                )
                let worstText = String(format: "Rotate, worst frame: %.2f ms", worstMs)
                Text(worstText + (overBudget ? " — over the 16.7 ms 60 fps budget" : ""))
                    .foregroundStyle(overBudget ? Color.orange : Color.secondary)
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        } else {
            // The benchmark runs off-main the first time this panel opens (120 reprojections),
            // so it is measured on demand rather than on every flight-open.
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Measuring map render budget (\(LandGeometry.mapResolution))…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func sourceSummary(_ source: FlightPlanSource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let release = source.ofpRelease {
                Text("Source: \(release)")
            }
            Text("File: \(source.sourceFilename)")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    /// The raw report text — the byte-identical acceptance string — or a plain-language
    /// stand-in when there is nothing to render.
    private var diagnosticText: String {
        let text = model.reportText
        return text.isEmpty ? "No sunrise or sunset along this route." : text
    }
}
