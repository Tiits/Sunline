import Foundation
import Observation
import SunlineCore

/// The on-disk flight library: one Codable JSON file per flight in the app's
/// `Documents/Flights` directory.
///
/// **Deletion is always confirmed, never a bare gesture.** A saved flight can carry an
/// observation made once at altitude that cannot be recreated, so ``delete(_:)`` exists
/// but the *decision* to call it belongs to a deliberate, confirmed UI action. Several
/// controls open that confirmation — a context menu, a detail-screen button, a trailing
/// swipe (full-swipe disabled, so it reveals a Delete button rather than firing on a
/// bumpy aircraft) — but each routes to the same prompt; none deletes on the gesture
/// alone.
@MainActor
@Observable
final class FlightLibraryStore {

    /// Saved flights, newest first.
    private(set) var flights: [SavedFlight] = []

    /// Files that would not decode — surfaced, never swallowed. A record from a newer
    /// app (an unknown schema version) or a corrupted file lands here so the day the
    /// format changes is visible rather than silent. Each entry is (filename, reason).
    private(set) var unreadable: [UnreadableFile] = []

    struct UnreadableFile: Identifiable {
        var id: String { file }
        let file: String
        let reason: String
    }

    /// Maps each decoded record's id to the file it came from, so ``delete(_:)`` removes
    /// the right file regardless of the filename scheme (which depends on fields that can
    /// change between releases of the same flight).
    private var urlsByID: [UUID: URL] = [:]

    private let directory: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = documents.appendingPathComponent("Flights", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        reload()
    }

    /// Re-read the directory. Decode failures are collected, not thrown.
    func reload() {
        let decoder = SavedFlight.makeDecoder()
        var loaded: [SavedFlight] = []
        var bad: [UnreadableFile] = []
        var urls: [UUID: URL] = [:]
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            do {
                let flight = try decoder.decode(SavedFlight.self, from: try Data(contentsOf: url))
                loaded.append(flight)
                urls[flight.id] = url
            } catch {
                bad.append(
                    UnreadableFile(file: url.lastPathComponent, reason: Self.describe(error)))
            }
        }
        flights = loaded.sorted { $0.savedAt > $1.savedAt }
        unreadable = bad.sorted { $0.file < $1.file }
        urlsByID = urls
    }

    /// Persist a flight and update the in-memory list in place. Atomic write; filenames
    /// are human-readable for debugging, but identity is the record's `id`.
    ///
    /// An existing record is written back to **its own file** (from ``urlsByID``), not a
    /// freshly derived name — re-anchoring changes `plan.startTime`, which the filename
    /// encodes, so recomputing it would orphan the old file and duplicate the record. The
    /// list is patched in place rather than re-read, so the frequent auto-persist of a
    /// re-anchor does not re-decode the whole directory.
    @discardableResult
    func save(_ flight: SavedFlight) throws -> URL {
        let url =
            urlsByID[flight.id] ?? directory.appendingPathComponent(Self.filename(for: flight))
        try SavedFlight.makeEncoder().encode(flight).write(to: url, options: .atomic)
        urlsByID[flight.id] = url
        if let index = flights.firstIndex(where: { $0.id == flight.id }) {
            flights[index] = flight
        } else {
            flights.append(flight)
        }
        flights.sort { $0.savedAt > $1.savedAt }
        return url
    }

    func flight(id: UUID) -> SavedFlight? { flights.first { $0.id == id } }

    /// Re-read one record straight from its file on disk and decode it, bypassing the
    /// in-memory copy. This is the honest half of the detail screen's reload check: after
    /// a waypoint edit auto-persists, the model adopts *this* — the decode-from-disk plan
    /// and report — so "recompute reproduces the saved report byte for byte" compares a
    /// fresh recompute against what is actually stored, a check that can genuinely fail
    /// rather than a value against itself. `nil` if the file is missing or unreadable.
    func reloadedFromDisk(id: UUID) -> SavedFlight? {
        guard let url = urlsByID[id], let data = try? Data(contentsOf: url) else { return nil }
        return try? SavedFlight.makeDecoder().decode(SavedFlight.self, from: data)
    }

    /// Permanently remove a saved flight's file, then refresh the list. Irreversible —
    /// the caller is responsible for the explicit confirmation this destroys (see the
    /// type doc). A flight whose file is already gone is a no-op after the reload.
    func delete(_ flight: SavedFlight) throws {
        if let url = urlsByID[flight.id] {
            try FileManager.default.removeItem(at: url)
        }
        reload()
    }

    // MARK: - Private

    private static func filename(for flight: SavedFlight) -> String {
        let number = flight.source?.flightNumber ?? flight.plan.name ?? "flight"
        let safe =
            number
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "")
        let short = flight.id.uuidString.prefix(8)
        return "\(safe)_\(dateStamp(flight.plan.startTime))_\(short).json"
    }

    /// `yyyy-MM-dd` in UTC, formatter-free so it is deterministic and concurrency-safe.
    private static func dateStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let error as SavedFlightError: return error.description
        case let error as CustomStringConvertible: return error.description
        default: return String(describing: error)
        }
    }
}
