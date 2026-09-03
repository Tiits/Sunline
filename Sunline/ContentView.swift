//
//  ContentView.swift
//  Sunline
//

import SunlineCore
import SwiftUI
import UniformTypeIdentifiers

/// The app root: a library of flights over a flight detail screen.
///
/// Navigation branches on horizontal size class rather than leaning on
/// `NavigationSplitView`'s automatic collapse, so the detail column's state is explicit in
/// both layouts. On iPad (regular) a `NavigationSplitView` puts a persistent sidebar over a
/// detail column that owns its own value-based ``waypointPath``. On iPhone (compact) a single
/// `NavigationStack` runs library → flight → waypoint list → editor, driven by ``selection``
/// and ``compactPath``. Popping the compact stack to the root clears ``selection``, so
/// re-selecting the same flight always pushes again; changing the flight resets the detail
/// drill-down in both layouts. See ``WaypointRoute``.
///
/// Import runs off the main actor and, on success, opens the fresh flight ready to save; on
/// failure it shows a staged, copyable error.
struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var store = FlightLibraryStore()
    /// The app's three persistent settings, created once here and injected into the
    /// environment so the library, its settings screen, and this view share one source of
    /// truth. Owns the appearance override applied at the root and the default OFP time base
    /// consumed by import.
    @State private var settings = AppSettings()
    /// The active flight: source of truth for what the detail shows and (on iPad) which
    /// sidebar row is highlighted. Import, save, and delete drive navigation through this.
    @State private var selection: LibrarySelection?

    /// The detail column's drill-down when a flight is open in the iPad split view: the
    /// waypoint list and editor pushed onto the detail's own stack. Reset whenever the
    /// selected flight changes, so the detail path never survives a sidebar change.
    @State private var waypointPath: [WaypointRoute] = []
    /// The single compact (iPhone) stack: library → flight → waypoint list → editor. The
    /// flight sits at the root, driven by ``selection``; waypoint pushes stack on top.
    @State private var compactPath = NavigationPath()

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

    /// A decoded flight transfer awaiting a duplicate decision. A transfer is a finished
    /// record (no preview / Save step), so its keep-both / replace prompt saves it directly
    /// rather than deferring to the import Save flow. Non-nil only while that prompt is up.
    @State private var duplicateTransfer: SavedFlight?
    @State private var showingTransferDuplicatePrompt = false

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactStack
            } else {
                splitView
            }
        }
        .onChange(of: selection) { _, newValue in
            // A change of selected flight resets the detail drill-down in both layouts: the
            // split view's detail path is emptied, and the compact stack is rebuilt to hold
            // just this flight. This is the fix for a detail path surviving a sidebar change.
            waypointPath = []
            var path = NavigationPath()
            if let newValue { path.append(newValue) }
            compactPath = path
        }
        .onChange(of: compactPath) { _, newPath in
            // Popped all the way back to the library (compact only): clear the selection so
            // re-selecting the same flight is a real change and pushes it again.
            if newPath.isEmpty { selection = nil }
        }
        // Accepts both an OFP PDF and a saved-flight JSON (a flight transfer). Which one a
        // picked file is gets decided by its content, not this list — the list only governs
        // what the picker will let the crew select.
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf, .json]) {
            result in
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
        // The transfer's own duplicate prompt: same criterion and same warning as a PDF
        // import, but a transfer is already a finished record, so each choice saves (or
        // discards) it directly rather than arming the import Save flow.
        .alert(
            "Possible duplicate", isPresented: $showingTransferDuplicatePrompt,
            presenting: duplicateTransfer
        ) { transfer in
            Button("Keep Both") { addTransfer(transfer, replacing: []) }
            Button("Replace", role: .destructive) {
                addTransfer(transfer, replacing: duplicateMatches.map(\.id))
            }
            Button("Cancel", role: .cancel) {
                duplicateTransfer = nil
                duplicateMatches = []
            }
        } message: { transfer in
            Text(transferDuplicateMessage(for: transfer))
        }
        .task {
            #if DEBUG
                autoImportIfRequested()
            #endif
        }
        // The appearance override, applied at the app's root: `.system` resolves to `nil`,
        // which defers to the device; `.light`/`.dark` pin Sunline regardless of iOS.
        .preferredColorScheme(settings.appearance.colorScheme)
        .environment(settings)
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

    // MARK: - Layout

    private var library: some View {
        LibraryView(
            store: store,
            selection: $selection,
            pendingImport: pendingImport,
            importing: importing,
            // The persistent side-by-side layout is the regular one; compact pushes to the
            // detail, so the list-side selection cue is only meaningful when regular. This is
            // read here, not inside the list: a `NavigationSplitView` sidebar column reports
            // its own width as compact even on iPad, so the size class is only trustworthy at
            // the top level.
            showsSelection: horizontalSizeClass == .regular,
            onImport: { showingImporter = true },
            onDelete: { pendingDelete = $0 }
        )
    }

    /// iPad (regular width): a persistent sidebar over a detail column that owns an explicit
    /// value-based stack for the waypoint drill-down. No `NavigationSplitView` collapse is
    /// involved — that only happens compact, and compact takes the other branch.
    private var splitView: some View {
        NavigationSplitView {
            library
        } detail: {
            NavigationStack(path: $waypointPath) {
                flightDetail(for: selection)
            }
        }
    }

    /// iPhone (compact width): one explicit stack. The flight is a push driven by
    /// ``selection``; its waypoint list and editor push on top via `WaypointRoute`, which
    /// ``FlightDetailView`` registers (it owns the flight's model). Popping to the root
    /// empties `compactPath`, which clears ``selection``.
    private var compactStack: some View {
        NavigationStack(path: $compactPath) {
            library
                .navigationDestination(for: LibrarySelection.self) { selection in
                    flightDetail(for: selection)
                }
        }
    }

    // MARK: - Detail

    /// The detail screen for one selection — a flight, or the empty placeholder. Shared by
    /// the split view's detail column and the compact stack's pushed flight, so both layouts
    /// build the exact same ``FlightDetailView`` from the same three sources.
    @ViewBuilder private func flightDetail(for selection: LibrarySelection?) -> some View {
        switch selection {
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
                    let filename = url.lastPathComponent
                    // Route by content, not extension: the picker accepts a PDF or a
                    // saved-flight JSON, and a transfer may be named anything.
                    switch try classify(url) {
                    case .pdf:
                        try await importOFP(url: url, filename: filename)
                    case .savedFlight:
                        try importTransfer(url: url, filename: filename)
                    case .unknown:
                        importFailure = ImportFailure(
                            stage: .transfer,
                            detail:
                                "the file is neither a PDF flight plan nor a Sunline saved flight",
                            context: filename)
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

    /// Read enough of the picked file to route it by content. Holds the security scope for
    /// the read and memory-maps rather than copies, so classifying a multi-megabyte PDF only
    /// touches its first bytes (the signature check short-circuits before any full parse).
    private func classify(_ url: URL) throws -> FlightFileKind {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return FlightFileClassifier.classify(data)
    }

    /// The OFP pipeline: import the PDF off the main actor, open it unsaved for preview, and
    /// surface a probable duplicate for the crew to resolve at Save.
    private func importOFP(url: URL, filename: String) async throws {
        let imported = try await OFPImportService.load(
            pdfURL: url, filename: filename, preferredBase: settings.defaultOFPTimeBase)
        pendingImport = imported
        selection = .imported
        // Re-importing a later release of the same flight is expected; never let two records
        // appear silently. Same flight number + OFP date is a probable duplicate.
        let matches = duplicates(of: imported)
        if !matches.isEmpty {
            duplicateMatches = matches
            showingDuplicatePrompt = true
        }
    }

    /// A flight transfer: decode the saved flight and route it into the library as-is — no
    /// recompute, no re-derivation. A probable duplicate is resolved before it lands;
    /// anything else is saved and selected immediately.
    private func importTransfer(url: URL, filename: String) throws {
        let flight = try decodeTransfer(url: url, filename: filename)
        let matches = duplicates(ofTransfer: flight)
        if matches.isEmpty {
            addTransfer(flight, replacing: [])
        } else {
            duplicateMatches = matches
            duplicateTransfer = flight
            showingTransferDuplicatePrompt = true
        }
    }

    /// Decode a picked saved-flight file. A schema-version mismatch — or any other decode
    /// failure — is surfaced on the staged error screen, the loud failure the format
    /// guarantees, never swallowed.
    private func decodeTransfer(url: URL, filename: String) throws -> SavedFlight {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        do {
            return try SavedFlight.makeDecoder().decode(SavedFlight.self, from: data)
        } catch let error as SavedFlightError {
            throw ImportFailure(stage: .transfer, error: error, context: filename)
        } catch {
            throw ImportFailure(
                stage: .transfer,
                detail: "the saved-flight file could not be read: \(error)",
                context: filename)
        }
    }

    /// Add a decoded transfer to the library. Keep-both with an id already present would
    /// overwrite in place rather than coexist (the store is keyed by record id), so a fresh
    /// id is minted in that one case; Replace deletes the collider first, freeing its id. The
    /// intended cross-device transfer lands in a library that has never seen the id.
    private func addTransfer(_ flight: SavedFlight, replacing ids: [UUID]) {
        var toSave = flight
        if ids.isEmpty, store.flight(id: toSave.id) != nil {
            toSave.id = UUID()
        }
        do {
            try store.save(toSave)
            for id in ids where id != toSave.id {
                if let old = store.flight(id: id) { try? store.delete(old) }
            }
            selection = .saved(toSave.id)
        } catch {
            errorMessage = "Couldn’t save the transferred flight.\n\n\(error)"
        }
        duplicateTransfer = nil
        duplicateMatches = []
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

    /// The transfer's duplicate check — the same flight-number-and-date criterion as a PDF
    /// import, applied to the decoded record's own provenance.
    private func duplicates(ofTransfer flight: SavedFlight) -> [SavedFlight] {
        guard let number = flight.source?.flightNumber, let date = flight.source?.ofpDate
        else { return [] }
        return store.flights.filter {
            $0.source?.flightNumber == number && $0.source?.ofpDate == date
        }
    }

    private func duplicateMessage(for imported: ImportedFlight) -> String {
        let number = imported.source.flightNumber ?? imported.plan.name ?? "This flight"
        let dateSuffix = imported.source.ofpDate.map { " (\($0))" } ?? ""
        return duplicateWarning(number: number, dateSuffix: dateSuffix)
    }

    private func transferDuplicateMessage(for flight: SavedFlight) -> String {
        let number = flight.source?.flightNumber ?? flight.plan.name ?? "This flight"
        let dateSuffix = flight.source?.ofpDate.map { " (\($0))" } ?? ""
        return duplicateWarning(number: number, dateSuffix: dateSuffix)
    }

    /// The keep-both / replace warning body, shared by the PDF-import and transfer prompts:
    /// names the flight and — when the saved copy carries observations — spells out that
    /// Replace destroys irreplaceable calibration data. `duplicateMatches` holds the records
    /// at risk in both cases.
    private func duplicateWarning(number: String, dateSuffix: String) -> String {
        var lines = ["\(number)\(dateSuffix) is already in your library."]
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
