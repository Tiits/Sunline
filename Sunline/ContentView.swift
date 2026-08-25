//
//  ContentView.swift
//  Sunline
//

import SunlineCore
import SwiftUI
import UniformTypeIdentifiers

/// The app root: a library sidebar over a flight detail pane. `NavigationSplitView`
/// is the split view on iPad and collapses to a navigation stack on iPhone — one tree
/// serves both. Import runs off the main actor and, on success, opens the fresh flight
/// ready to save; on failure it shows a staged, copyable error.
struct ContentView: View {
    @State private var store = FlightLibraryStore()
    @State private var selection: LibrarySelection?
    @State private var pendingImport: ImportedFlight?
    @State private var showingImporter = false
    @State private var importing = false
    @State private var importFailure: ImportFailure?
    @State private var errorMessage: String?

    /// A saved flight the user has asked to delete; drives the confirmation alert.
    @State private var pendingDelete: SavedFlight?

    /// Saved records the current import duplicates (same flight number + OFP date); drives
    /// the keep-both / replace prompt. Non-empty only while that prompt is up.
    @State private var duplicateMatches: [SavedFlight] = []
    @State private var showingDuplicatePrompt = false
    /// If the user chose "replace", the ids to remove once the import is saved.
    @State private var pendingReplaceIDs: [UUID] = []

    /// The bundled sample, loaded once. A load failure is surfaced, not hidden.
    private let samplePlan: FlightPlan?
    private let sampleLoadError: String?

    init() {
        do {
            samplePlan = try SampleFlightPlan.lx19()
            sampleLoadError = nil
        } catch {
            samplePlan = nil
            sampleLoadError = String(describing: error)
        }
    }

    var body: some View {
        NavigationSplitView {
            LibraryView(
                store: store,
                selection: $selection,
                pendingImport: pendingImport,
                samplePlan: samplePlan,
                importing: importing,
                onImport: { showingImporter = true },
                onDelete: { pendingDelete = $0 }
            )
        } detail: {
            detail
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf]) { result in
            handlePicked(result)
        }
        .sheet(item: $importFailure) { failure in
            ImportErrorView(failure: failure)
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Delete this flight?",
            isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let flight = pendingDelete { performDelete(flight) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage(pendingDelete))
        }
        .alert(
            "Possible duplicate", isPresented: $showingDuplicatePrompt,
            presenting: pendingImport
        ) { _ in
            Button("Keep Both") {}
            Button("Replace", role: .destructive) {
                pendingReplaceIDs = duplicateMatches.map(\.id)
            }
            Button("Cancel", role: .cancel) {
                pendingImport = nil
                pendingReplaceIDs = []
                selection = nil
            }
        } message: { imported in
            Text(duplicateMessage(for: imported))
        }
        .task {
            #if DEBUG
                autoImportIfRequested()
            #endif
        }
    }

    #if DEBUG
        /// Verification-only: import the PDF whose path is passed in the
        /// `SUNLINE_AUTOIMPORT` environment variable, driving the real ``OFPImportService``
        /// and detail flow without the document picker (which the Simulator's file provider
        /// makes hard to script). Compiled out of release builds.
        private func autoImportIfRequested() {
            guard let path = ProcessInfo.processInfo.environment["SUNLINE_AUTOIMPORT"],
                !path.isEmpty
            else { return }
            handlePicked(.success(URL(fileURLWithPath: path)))
        }
    #endif

    // MARK: - Detail

    @ViewBuilder private var detail: some View {
        switch selection {
        case .sample:
            if let samplePlan {
                FlightDetailView(
                    context: .sample(samplePlan), onSave: handleSave,
                    reloadFromDisk: { store.reloadedFromDisk(id: $0) }
                )
                .id(LibrarySelection.sample)
            } else {
                errorState(sampleLoadError ?? "The bundled sample could not be loaded.")
            }
        case .imported:
            if let pendingImport {
                FlightDetailView(
                    context: FlightContext(imported: pendingImport), onSave: handleSave,
                    reloadFromDisk: { store.reloadedFromDisk(id: $0) }
                )
                .id(pendingImport.id)
            } else {
                placeholder
            }
        case .saved(let id):
            if let flight = store.flight(id: id) {
                FlightDetailView(
                    context: FlightContext(saved: flight), onSave: handleSave,
                    onDelete: { pendingDelete = store.flight(id: $0) },
                    reloadFromDisk: { store.reloadedFromDisk(id: $0) }
                )
                .id(id)
            } else {
                placeholder
            }
        case nil:
            placeholder
        }
    }

    private var placeholder: some View {
        ContentUnavailableView {
            Label("No Flight Selected", systemImage: "airplane")
        } description: {
            Text("Pick a flight from the library, or import an OFP.")
        }
    }

    private func errorState(_ text: String) -> some View {
        ContentUnavailableView {
            Label("Couldn’t load the flight", systemImage: "exclamationmark.triangle")
        } description: {
            Text(text)
        }
    }

    // MARK: - Import

    private func handlePicked(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            importFailure = ImportFailure(
                stage: .extraction,
                detail: "could not open the selected file: \(error.localizedDescription)")
        case .success(let url):
            importing = true
            pendingReplaceIDs = []  // a new import starts with no pending replacement
            Task {
                do {
                    let imported = try await OFPImportService.load(
                        pdfURL: url, filename: url.lastPathComponent)
                    pendingImport = imported
                    selection = .imported
                    // Re-importing a later release of the same flight is expected; never
                    // let two records appear silently. Same flight number + OFP date is a
                    // probable duplicate — surface it and let the crew decide.
                    let matches = duplicates(of: imported)
                    if !matches.isEmpty {
                        duplicateMatches = matches
                        showingDuplicatePrompt = true
                    }
                } catch let failure as ImportFailure {
                    importFailure = failure
                } catch {
                    importFailure = ImportFailure(
                        stage: .extraction, detail: String(describing: error),
                        context: url.lastPathComponent)
                }
                importing = false
            }
        }
    }

    /// Saved records the import probably duplicates: same flight number **and** OFP date.
    /// Both must be present to match, so a missing field never triggers a false positive.
    private func duplicates(of imported: ImportedFlight) -> [SavedFlight] {
        guard let number = imported.source.flightNumber, let date = imported.source.ofpDate
        else { return [] }
        return store.flights.filter {
            $0.source?.flightNumber == number && $0.source?.ofpDate == date
        }
    }

    private func duplicateMessage(for imported: ImportedFlight) -> String {
        let number = imported.source.flightNumber ?? imported.plan.name ?? "This flight"
        let date = imported.source.ofpDate.map { " (\($0))" } ?? ""
        var lines = ["\(number)\(date) is already in your library."]
        let observationCount = duplicateMatches.reduce(0) { $0 + $1.observations.count }
        if observationCount > 0 {
            let obs = observationCount == 1 ? "1 observation" : "\(observationCount) observations"
            lines.append(
                "The saved copy carries \(obs) — irreplaceable calibration data that Replace "
                    + "would permanently destroy.")
        }
        lines.append("Keep both, or replace the saved copy?")
        return lines.joined(separator: "\n\n")
    }

    // MARK: - Save

    /// Persist a snapshot. This serves two paths: the first save of an imported flight,
    /// and every in-place observation edit of an already-saved one (same id → overwrites
    /// the same file). Replacement of a duplicated record only runs on a genuinely new
    /// record, so an observation edit can never trip it.
    private func handleSave(_ snapshot: SavedFlight) {
        let isNewRecord = store.flight(id: snapshot.id) == nil
        do {
            try store.save(snapshot)
            if isNewRecord {
                // Clear the stale "Imported — unsaved" row now that it has a saved copy.
                pendingImport = nil
                // Honour a "replace" choice: remove the older record(s), never the new one.
                for id in pendingReplaceIDs where id != snapshot.id {
                    if let old = store.flight(id: id) { try? store.delete(old) }
                }
                pendingReplaceIDs = []
                selection = .saved(snapshot.id)
            }
        } catch {
            errorMessage = "Couldn’t save the flight.\n\n\(error)"
        }
    }

    // MARK: - Delete

    private func performDelete(_ flight: SavedFlight) {
        pendingDelete = nil
        do {
            try store.delete(flight)
            if selection == .saved(flight.id) { selection = nil }
        } catch {
            errorMessage = "Couldn’t delete the flight.\n\n\(error)"
        }
    }

    /// The confirmation message. A flight carrying observations gets a *specific* warning
    /// that irreplaceable calibration data is being destroyed — not a generic prompt.
    private func deleteMessage(_ flight: SavedFlight?) -> String {
        guard let flight else { return "" }
        let title = FlightSummary.title(name: flight.plan.name, source: flight.source)
        let route = FlightSummary.route(flight.plan)
        let count = flight.observations.count
        if count > 0 {
            let obs = count == 1 ? "1 observation" : "\(count) observations"
            return
                "\(title) · \(route) carries \(obs) — irreplaceable calibration data recorded in "
                + "flight. Deleting it destroys that data permanently. This can’t be undone."
        }
        return "\(title) · \(route) will be permanently removed. This can’t be undone."
    }
}

#Preview {
    ContentView()
}
