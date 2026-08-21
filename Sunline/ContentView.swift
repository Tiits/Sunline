//
//  ContentView.swift
//  Sunline
//

import SunlineCore
import SwiftUI

/// The flight timeline — the app's primary screen. A takeoff picker over the bundled
/// sample plan, the day/night timeline band, one card per solar event, and the raw
/// diagnostic report tucked behind a disclosure at the bottom.
struct ContentView: View {
    @State private var model = FlightReportModel()
    @State private var showingDiagnostics = false

    private static let utc = TimeZone(identifier: "UTC")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    takeoffPicker

                    if let errorText = model.errorText {
                        errorView(errorText)
                    } else if let plan = model.plan, let report = model.report {
                        RouteMapView(plan: plan, report: report, model: model)
                        timeline(plan: plan, report: report)
                        eventsSection(report: report, startTime: plan.startTime)
                        nearMissSection(report: report)
                    }

                    diagnostics
                }
                .padding()
            }
            .navigationTitle("Sunline")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Takeoff picker

    private var takeoffPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            DatePicker(
                "Takeoff",
                selection: $model.takeoff,
                displayedComponents: [.date, .hourAndMinute]
            )
            .environment(\.timeZone, Self.utc)

            Text("LX19 · KEWR → LSZH · times in UTC (Z)")
                .font(.footnote)
                .foregroundStyle(.secondary)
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
                    EventCardView(event: event, startTime: startTime)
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

    // MARK: - Error

    private func errorView(_ text: String) -> some View {
        ContentUnavailableView {
            Label("Couldn’t load the flight", systemImage: "exclamationmark.triangle")
        } description: {
            Text(text)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Diagnostics

    private var diagnostics: some View {
        DisclosureGroup("Diagnostic report", isExpanded: $showingDiagnostics) {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "Computed in \(model.computeMilliseconds, format: .number.precision(.fractionLength(2))) ms"
                )
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

                if model.mapScrubMicroseconds > 0 {
                    Text(
                        "Map scrub frame \(model.mapScrubMicroseconds, format: .number.precision(.fractionLength(1))) µs (day/night cap + aircraft)"
                    )
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                if model.mapReprojectMicroseconds > 0 {
                    Text(
                        "Map rotation frame \(model.mapReprojectMicroseconds, format: .number.precision(.fractionLength(1))) µs (re-project land + route + markers)"
                    )
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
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
    }

    /// The raw report text — the byte-identical acceptance string — or a plain-language
    /// stand-in when there is nothing to render.
    private var diagnosticText: String {
        if let errorText = model.errorText { return errorText }
        let text = model.reportText
        return text.isEmpty ? "No sunrise or sunset along this route." : text
    }
}

#Preview {
    ContentView()
}
