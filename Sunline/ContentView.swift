//
//  ContentView.swift
//  Sunline
//

import SwiftUI

/// Walking-skeleton view: a takeoff picker over one fixed sample plan, the compute
/// time, and the full report text. Deliberately unstyled — this exists to get real
/// core output in front of a domain expert, not to be a UI.
struct ContentView: View {
    @State private var model = FlightReportModel()

    private static let utc = TimeZone(identifier: "UTC")!

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Sample data: LX19 KEWR→LSZH (2026-08-18). Fixed reference plan.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                DatePicker(
                    "Takeoff (UTC)",
                    selection: $model.takeoff,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .environment(\.timeZone, Self.utc)

                Text(
                    "Computed in \(model.computeMilliseconds, format: .number.precision(.fractionLength(2))) ms"
                )
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

                Divider()

                ScrollView {
                    Text(reportBody)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("Sunline")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// The report text, or a plain-language stand-in when there is nothing to show.
    private var reportBody: String {
        if let errorText = model.errorText { return errorText }
        let text = model.reportText
        return text.isEmpty ? "No sunrise or sunset along this route." : text
    }
}

#Preview {
    ContentView()
}
