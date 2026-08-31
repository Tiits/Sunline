import Foundation
import SunlineCore

/// The export half of flight transfer: turns a saved flight into a shareable file carrying
/// its `SavedFlight` JSON.
///
/// The bytes are exactly what the library stores — the same ``SavedFlight/makeEncoder()`` —
/// so a transfer is byte-for-byte, never a re-encode that could drift. The file is written
/// to a temporary directory under a **human-recognisable** name (flight number and date),
/// because that is the name AirDrop, Mail and Files surface to the person receiving it.
enum FlightExport {

    /// A recognisable filename such as `LX19_2026-08-18.json`: the flight number (falling
    /// back to the plan name, then a constant) and the flight's UTC start day. Slashes and
    /// spaces are stripped so it is a valid, tidy filename.
    static func suggestedFilename(for flight: SavedFlight) -> String {
        let number = flight.source?.flightNumber ?? flight.plan.name ?? "flight"
        let safe =
            number
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "")
        return "\(safe)_\(dateStamp(flight.plan.startTime)).json"
    }

    /// Encode `flight` and write it to a temp file named ``suggestedFilename(for:)``,
    /// returning the URL to hand to a `ShareLink`. The share sheet reads the file by name,
    /// so the name is the whole point of writing to disk rather than sharing raw data.
    ///
    /// - Throws: an encoding or file-write error.
    static func writeTemporaryFile(for flight: SavedFlight) throws -> URL {
        let data = try SavedFlight.makeEncoder().encode(flight)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlightExports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(suggestedFilename(for: flight))
        try data.write(to: url, options: .atomic)
        return url
    }

    /// `yyyy-MM-dd` in UTC, formatter-free so it is deterministic and concurrency-safe —
    /// the same stamp scheme the library uses for its filenames.
    private static func dateStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
