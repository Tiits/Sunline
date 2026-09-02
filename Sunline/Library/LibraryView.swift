import SunlineCore
import SwiftUI

/// Which flight the library has selected: the current unsaved import, or a saved record
/// by id.
enum LibrarySelection: Hashable {
    case imported
    case saved(UUID)
}

/// How the saved-flight list is ordered. The library holds tens of flights, so this stays
/// deliberately small. Its field and direction persist across launches via ``AppSettings``.
enum FlightSortField: String, CaseIterable, Identifiable {
    case flightDate = "Flight date"
    case flightNumber = "Flight number"
    case saved = "When saved"
    var id: String { rawValue }
}

/// The library sidebar: a list of saved flights and the current unsaved import if any —
/// each row a flight number, route, date, and one-line event summary. When it holds
/// nothing, a real empty state points at import. Selection drives the detail pane (a push
/// on iPhone). Saved flights can be sorted, searched, and deleted. Delete is offered by
/// both a long-press menu and a trailing swipe, but neither destroys anything directly:
/// each routes to the parent's confirmation, which warns specifically when a flight
/// carries observations.
struct LibraryView: View {
    let store: FlightLibraryStore
    @Binding var selection: LibrarySelection?
    let pendingImport: ImportedFlight?
    let importing: Bool
    let onImport: () -> Void
    /// Request deletion of a saved flight — the parent runs the confirmation.
    let onDelete: (SavedFlight) -> Void

    @Environment(AppSettings.self) private var settings
    @State private var searchText = ""
    @State private var showingSettings = false

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The library has nothing to show: no saved flights, no unsaved import, no unreadable
    /// files, and no active search. This is the fresh-install state now that the app ships
    /// no bundled sample — a real empty state that points the crew at import.
    private var isEmptyLibrary: Bool {
        !isSearching && pendingImport == nil && store.flights.isEmpty
            && store.unreadable.isEmpty && !importing
    }

    /// Saved flights after search filtering and the chosen sort.
    private var visibleFlights: [SavedFlight] {
        store.flights.filter(matchesSearch).sorted(by: ordering)
    }

    var body: some View {
        List(selection: $selection) {
            // Search collapses the view to just the matching saved flights; the pinned
            // sample / import / unreadable sections would only be noise then.
            if !isSearching, let pendingImport {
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

            if !visibleFlights.isEmpty {
                Section(isSearching ? "Results" : "Flights") {
                    ForEach(visibleFlights) { flight in
                        row(
                            title: FlightSummary.title(
                                name: flight.plan.name, source: flight.source),
                            route: FlightSummary.route(flight.plan),
                            date: FlightSummary.dateLine(flight.plan),
                            detail: FlightSummary.events(flight.report),
                            badge: observationBadge(flight)
                        )
                        .tag(LibrarySelection.saved(flight.id))
                        .contextMenu {
                            Button(role: .destructive) {
                                onDelete(flight)
                            } label: {
                                Label("Delete…", systemImage: "trash")
                            }
                        }
                        // A second route to the same confirmation, not a shortcut past
                        // it: full swipe is disabled, so the swipe reveals a Delete
                        // button that hands off to the parent's guarded prompt — a
                        // flight with observations still gets its irreplaceable-data
                        // warning.
                        //
                        // The button is a plain red-tinted one, NOT `role: .destructive`:
                        // a destructive swipe action makes the List optimistically animate
                        // the row out the instant it's tapped, so the row vanished and then
                        // reappeared behind the confirmation until the user decided. Here the
                        // tap only opens the prompt; nothing leaves the list until the parent
                        // actually deletes on confirm.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                onDelete(flight)
                            } label: {
                                Label("Delete…", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                }
            }

            if !isSearching, !store.unreadable.isEmpty {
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
        // No explicit placement: on iOS 26 the system renders search as a bottom Liquid
        // Glass capsule by default; on iOS 18–25 `.automatic` resolves to the top nav-bar
        // drawer, exactly as before. Step 2 pins it always-visible on iOS 26 (below).
        .searchable(
            text: $searchText,
            prompt: "Flight number, origin, destination"
        )
        .overlay {
            if isSearching && visibleFlights.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if isEmptyLibrary {
                ContentUnavailableView {
                    Label("No Flights", systemImage: "airplane")
                } description: {
                    Text("Import an OFP to compute its sunrise and sunset timing.")
                } actions: {
                    Button(action: onImport) {
                        Label("Import OFP", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importing)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                sortMenu
            }
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: onImport) {
                    Label("Import OFP", systemImage: "square.and.arrow.down")
                }
                .disabled(importing)
            }
            // iOS 26 only: pin the searchable field into the bottom bar so it stays
            // always-visible (Settings-style), rather than the default capsule that
            // minimises on scroll. Deliberately not `.searchToolbarBehavior(.minimize)`
            // — that collapses the field, the opposite of what we want.
            //
            // `DefaultToolbarItem` is an iOS 26 SDK symbol, so it needs a COMPILE-time
            // guard, not just a runtime one: `#available` gates the call on the device's
            // OS, but the symbol must still exist in the SDK being built against. Older
            // toolchains have no such symbol, so `#if compiler(>=6.2)` — the Swift version
            // that ships with the Xcode 26 / iOS 26 SDK — compiles it only there. Below
            // that, search falls back to `.searchable`'s `.automatic` top drawer, exactly
            // as on iOS 18–25.
            //
            // The false branch is a *compatibility shim so an older SDK can still compile
            // this file* — it is not a shipped product configuration. Release builds are
            // archived from Xcode 26+, where the guard is always true, so the bottom-bar
            // path is the one that actually ships. CI builds on macos-26 for the same
            // reason (see `.github/workflows/ci.yml`); do not mistake the fallback for a
            // supported runtime path.
            #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
            #endif
        }
        .overlay {
            if importing {
                ProgressView("Importing…")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .sheet(isPresented: $showingSettings) {
            // Re-inject the settings object: sheet content roots a new presentation, and the
            // screen reads `AppSettings` from the environment, so hand it across explicitly
            // rather than relying on implicit inheritance.
            SettingsView()
                .environment(settings)
        }
    }

    private var sortMenu: some View {
        @Bindable var settings = settings
        return Menu {
            Picker("Sort by", selection: $settings.librarySortField) {
                ForEach(FlightSortField.allCases) { field in
                    Text(field.rawValue).tag(field)
                }
            }
            Divider()
            Picker("Order", selection: $settings.librarySortAscending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
    }

    // MARK: - Search & sort

    private func matchesSearch(_ flight: SavedFlight) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return true }
        let haystack = [
            flight.source?.flightNumber,
            flight.plan.name,
            flight.plan.departure?.identifier,
            flight.plan.arrival?.identifier,
        ]
        .compactMap { $0?.lowercased() }
        return haystack.contains { $0.contains(query) }
    }

    /// A proper comparator: operands are swapped to reverse, so it stays a strict weak
    /// ordering rather than negating a `<` (which mishandles ties).
    private func ordering(_ a: SavedFlight, _ b: SavedFlight) -> Bool {
        let (lhs, rhs) = settings.librarySortAscending ? (a, b) : (b, a)
        switch settings.librarySortField {
        case .flightDate:
            return lhs.plan.startTime < rhs.plan.startTime
        case .saved:
            return lhs.savedAt < rhs.savedAt
        case .flightNumber:
            let l = FlightSummary.title(name: lhs.plan.name, source: lhs.source)
            let r = FlightSummary.title(name: rhs.plan.name, source: rhs.source)
            // Compare the numeric portion as an integer so LX19 sorts before LX154,
            // not after it (a plain string compare stops at the first differing digit).
            return FlightNumberOrdering.compare(l, r) == .orderedAscending
        }
    }

    /// A count badge when a flight carries observations — the thing that makes it a
    /// calibration datum, and what a delete must warn about.
    private func observationBadge(_ flight: SavedFlight) -> String? {
        let count = flight.observations.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 obs" : "\(count) obs"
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
