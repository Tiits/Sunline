import Foundation
import Observation
import SunlineCore

/// The on-disk flight library: one Codable JSON file per flight in the app's
/// `Documents/Flights` directory.
///
/// **Add-only, by design.** A saved flight will eventually carry an observation made
/// once at altitude that cannot be recreated; deletion of that is not a swipe gesture's
/// job. If deletion is ever added it should be explicit and confirmed, so there is no
/// `delete` here.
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
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            do {
                loaded.append(try decoder.decode(SavedFlight.self, from: try Data(contentsOf: url)))
            } catch {
                bad.append(
                    UnreadableFile(file: url.lastPathComponent, reason: Self.describe(error)))
            }
        }
        flights = loaded.sorted { $0.savedAt > $1.savedAt }
        unreadable = bad.sorted { $0.file < $1.file }
    }

    /// Persist a flight and refresh the list. Atomic write; filenames are
    /// human-readable for debugging, but identity is the record's `id`.
    @discardableResult
    func save(_ flight: SavedFlight) throws -> URL {
        let url = directory.appendingPathComponent(Self.filename(for: flight))
        try SavedFlight.makeEncoder().encode(flight).write(to: url, options: .atomic)
        reload()
        return url
    }

    func flight(id: UUID) -> SavedFlight? { flights.first { $0.id == id } }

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
