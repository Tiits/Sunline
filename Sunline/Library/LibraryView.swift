import SunlineCore
import SwiftUI

/// Which flight the library has selected: the bundled sample, the current unsaved
/// import, or a saved record by id.
enum LibrarySelection: Hashable {
    case sample
    case imported
    case saved(UUID)
}

/// The library sidebar: a list of saved flights, the current unsaved import if any, and
/// the bundled sample — each row a flight number, route, date, and one-line event
/// summary. Selection drives the detail pane (a push on iPhone).
struct LibraryView: View {
    let store: FlightLibraryStore
    @Binding var selection: LibrarySelection?
    let pendingImport: ImportedFlight?
    let samplePlan: FlightPlan?
    let importing: Bool
    let onImport: () -> Void

    var body: some View {
        List(selection: $selection) {
            if let pendingImport {
                Section("Imported — unsaved") {
                    row(
                        title: FlightSummary.title(
                            name: pendingImport.plan.name, source: pendingImport.source),
                        route: FlightSummary.route(pendingImport.plan),
                        date: FlightSummary.dateLine(pendingImport.plan),
                        detail: FlightSummary.events(pendingImport.report),
                        badge: "Unsaved"
                    )
                    .tag(LibrarySelection.imported)
                }
            }

            if !store.flights.isEmpty {
                Section("Flights") {
                    ForEach(store.flights) { flight in
                        row(
                            title: FlightSummary.title(
                                name: flight.plan.name, source: flight.source),
                            route: FlightSummary.route(flight.plan),
                            date: FlightSummary.dateLine(flight.plan),
                            detail: FlightSummary.events(flight.report),
                            badge: nil
                        )
                        .tag(LibrarySelection.saved(flight.id))
                    }
                }
            }

            if let samplePlan {
                Section("Sample") {
                    row(
                        title: FlightSummary.title(name: samplePlan.name, source: nil),
                        route: FlightSummary.route(samplePlan),
                        date: FlightSummary.dateLine(samplePlan),
                        detail: "Bundled reference flight",
                        badge: "Sample"
                    )
                    .tag(LibrarySelection.sample)
                }
            }

            if !store.unreadable.isEmpty {
                Section("Unreadable files") {
                    ForEach(store.unreadable) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(file.file, systemImage: "exclamationmark.triangle")
                                .font(.footnote.weight(.semibold))
                            Text(file.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onImport) {
                    Label("Import OFP", systemImage: "square.and.arrow.down")
                }
                .disabled(importing)
            }
        }
        .overlay {
            if importing {
                ProgressView("Importing…")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
    }

    private func row(title: String, route: String, date: String, detail: String, badge: String?)
        -> some View
    {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
            }
            Text("\(route) · \(date)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
