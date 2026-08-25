import SunlineCore
import SwiftUI

/// The flight's waypoints, listed for reading first and editing second — the screen the
/// crew uses to check the imported plan against the paper OFP in front of them.
///
/// Each row shows the identifier, its UTC and elapsed time, flight level, and position,
/// with a small marker wherever a value is no longer the imported one (hand-edited, or a
/// dead-reckoned coordinate). A bulk time shift is summarised in a banner rather than
/// stamped on every row it touched — twenty-two identical pencils would say nothing.
/// Tapping a row opens the editor.
struct WaypointListView: View {
    let model: FlightReportModel

    var body: some View {
        List {
            if let plan = model.plan {
                if model.isSample {
                    Section { sampleNotice }
                }
                if let shift = model.lastBulkShift {
                    Section { bulkShiftBanner(shift) }
                }
                if let rollUp = provenanceRollUp(plan) {
                    Section { rollUp }
                }
                Section {
                    ForEach(plan.waypoints) { waypoint in
                        NavigationLink {
                            WaypointEditorView(model: model, waypoint: waypoint)
                        } label: {
                            WaypointRow(
                                waypoint: waypoint,
                                anchor: model.planAnchor,
                                timeIsBulkShifted: model.bulkShiftedIDs.contains(waypoint.id))
                        }
                    }
                } header: {
                    Text("\(plan.waypoints.count) waypoints · times in UTC (Z)")
                } footer: {
                    legend
                }
            } else {
                ContentUnavailableView("No waypoints", systemImage: "list.bullet.rectangle")
            }
        }
        .navigationTitle("Waypoints")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sample notice (the "edits aren't saved" trap, made explicit)

    private var sampleNotice: some View {
        Label(
            "Sample flight — edits preview live but aren't saved. Import an OFP to keep changes.",
            systemImage: "flask"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    // MARK: - Bulk-shift banner (session summary, not per-row)

    private func bulkShiftBanner(_ shift: FlightReportModel.BulkShiftSummary) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.right.to.line.compact")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(shift.count) waypoint\(shift.count == 1 ? "" : "s") shifted "
                        + "\(TimelineFormat.signedDelta(shift.delta))"
                )
                .font(.subheadline.weight(.semibold))
                Text("everything after \(shift.afterIdentifier) moved by the same amount")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                model.dismissBulkShiftBanner()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss shift summary")
        }
    }

    // MARK: - Provenance roll-up (reload-stable, from the data)

    /// A compact "what differs from the paper" summary drawn straight from per-field
    /// provenance, so it survives a reload even though the bulk-shift banner (which needs
    /// the pre-shift reference for its delta) does not. `nil` when nothing has been touched.
    private func provenanceRollUp(_ plan: FlightPlan) -> AnyView? {
        let times = plan.waypoints.filter { $0.provenance.elapsed == .userEntered }.count
        let levels = plan.waypoints.filter { $0.provenance.vertical == .userEntered }.count
        let positions = plan.waypoints.filter { $0.provenance.coordinate == .userEntered }.count
        let derived = plan.waypoints.filter { $0.provenance.coordinate == .derived }.count
        let lowConfidence = plan.waypoints.filter {
            $0.provenance.coordinate == .derived && $0.derivedConfidence == .low
        }.count
        if times + levels + positions == 0 && derived == 0 { return nil }

        var parts: [String] = []
        if times > 0 { parts.append("\(times) time\(times == 1 ? "" : "s")") }
        if levels > 0 { parts.append("\(levels) level\(levels == 1 ? "" : "s")") }
        if positions > 0 { parts.append("\(positions) position\(positions == 1 ? "" : "s")") }

        return AnyView(
            VStack(alignment: .leading, spacing: 4) {
                if !parts.isEmpty {
                    Label(
                        "Edited: \(parts.joined(separator: ", "))",
                        systemImage: ProvenanceMark.userEntered.symbol
                    )
                    .foregroundStyle(.primary)
                }
                if derived > 0 {
                    Label {
                        Text(
                            "\(derived) dead-reckoned position\(derived == 1 ? "" : "s")"
                                + (lowConfidence > 0 ? " · \(lowConfidence) low-confidence" : ""))
                    } icon: {
                        Image(systemName: ProvenanceMark.derived.symbol)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .font(.footnote))
    }

    // MARK: - Legend

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("hand-edited value", systemImage: ProvenanceMark.userEntered.symbol)
            Label("dead-reckoned position", systemImage: ProvenanceMark.derived.symbol)
            Label(
                "low-confidence dead reckoning",
                systemImage: ProvenanceMark.lowConfidence.symbol)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }
}

/// The provenance markers the list draws, kept in one place so the legend and the rows
/// cannot drift apart.
enum ProvenanceMark {
    case userEntered
    case derived
    case lowConfidence

    var symbol: String {
        switch self {
        case .userEntered: return "pencil"
        case .derived: return "compass.drawing"
        case .lowConfidence: return "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .userEntered: return .accentColor
        case .derived: return .secondary
        case .lowConfidence: return .orange
        }
    }
}

/// One waypoint row: readable at a glance, with markers only where a value left its
/// imported origin.
private struct WaypointRow: View {
    let waypoint: Waypoint
    let anchor: Date
    /// Whether this row's time marker is suppressed because it rode a bulk shift (the
    /// banner speaks for it) rather than being edited on its own.
    let timeIsBulkShifted: Bool

    private var utc: Date { anchor.addingTimeInterval(waypoint.elapsed) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(waypoint.id)
                    .font(.headline)
                HStack(spacing: 6) {
                    Text(positionText)
                    Text("·")
                    Text(TimelineFormat.verticalLabel(waypoint.vertical))
                    if let mark = verticalMark { marker(mark) }
                    if let mark = positionMark { marker(mark) }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 5) {
                    if let mark = timeMark { marker(mark) }
                    Text(TimelineFormat.zulu(utc))
                        .font(.subheadline.monospacedDigit())
                }
                Text(TimelineFormat.elapsed(waypoint.elapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var positionText: String {
        waypoint.coordinate.map(TimelineFormat.coordinate) ?? "unresolved"
    }

    private func marker(_ mark: ProvenanceMark) -> some View {
        Image(systemName: mark.symbol)
            .font(.caption2)
            .foregroundStyle(mark.tint)
            .accessibilityLabel(accessibilityLabel(mark))
    }

    private func accessibilityLabel(_ mark: ProvenanceMark) -> String {
        switch mark {
        case .userEntered: return "hand-edited"
        case .derived: return "dead-reckoned"
        case .lowConfidence: return "low-confidence dead reckoning"
        }
    }

    private var timeMark: ProvenanceMark? {
        guard waypoint.provenance.elapsed == .userEntered, !timeIsBulkShifted else { return nil }
        return .userEntered
    }

    private var verticalMark: ProvenanceMark? {
        waypoint.provenance.vertical == .userEntered ? .userEntered : nil
    }

    private var positionMark: ProvenanceMark? {
        switch waypoint.provenance.coordinate {
        case .userEntered: return .userEntered
        case .derived: return waypoint.derivedConfidence == .low ? .lowConfidence : .derived
        case .imported: return nil
        }
    }
}
