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
    @State private var saveError: String?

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
                onImport: { showingImporter = true }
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
            "Couldn’t save the flight",
            isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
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
                FlightDetailView(context: .sample(samplePlan), onSave: handleSave)
                    .id(LibrarySelection.sample)
            } else {
                errorState(sampleLoadError ?? "The bundled sample could not be loaded.")
            }
        case .imported:
            if let pendingImport {
                FlightDetailView(
                    context: FlightContext(imported: pendingImport), onSave: handleSave
                )
                .id(pendingImport.id)
            } else {
                placeholder
            }
        case .saved(let id):
            if let flight = store.flight(id: id) {
                FlightDetailView(context: FlightContext(saved: flight), onSave: handleSave)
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
            Task {
                do {
                    let imported = try await OFPImportService.load(
                        pdfURL: url, filename: url.lastPathComponent)
                    pendingImport = imported
                    selection = .imported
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

    // MARK: - Save

    private func handleSave(_ snapshot: SavedFlight) {
        do {
            try store.save(snapshot)
            pendingImport = nil
            selection = .saved(snapshot.id)
        } catch {
            saveError = String(describing: error)
        }
    }
}

#Preview {
    ContentView()
}
