import Foundation

/// Deterministic identifiers derived from content, for value types whose identity
/// must survive recomputation, encoding, and reload — never a random `UUID()`.
///
/// A ``SolarEvent``'s id is a *reference target*: a saved `FlightObservation` records
/// which crossing it was made against, and the finder recomputes the report on every
/// load. A per-run random id would orphan that observation the first time the flight
/// is reopened — corrupting the calibration dataset silently. So the id is a pure
/// function of the content that defines the event.
///
/// The hash is deliberately **not** Swift's `Hasher`: its seed is randomized per
/// process (unless `SWIFT_DETERMINISTIC_HASHING` is set), so `hashValue` is not
/// stable across runs. FNV-1a is a fixed, well-specified function of the bytes and
/// needs neither CryptoKit (Apple-only) nor any state, so it stays pure Swift and
/// Linux-safe like the rest of the core.
enum StableIdentifier {

    /// A deterministic ``UUID`` for `content`, identical across processes, builds, and
    /// platforms for identical input.
    ///
    /// The 128 bits are two FNV-1a/64 hashes of the UTF-8 bytes — the second over a
    /// salted copy so the halves cannot coincide for short input — stamped with the
    /// RFC 9562 version-8 (custom) and variant bits, so the result is a well-formed
    /// UUID rather than opaque bytes.
    static func uuid(from content: String) -> UUID {
        let bytes = Array(content.utf8)
        let hi = fnv1a64(bytes)
        let lo = fnv1a64([0x9e] + bytes)  // salt distinguishes the low half
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            b[i] = UInt8(truncatingIfNeeded: hi >> (8 * (7 - i)))
            b[8 + i] = UInt8(truncatingIfNeeded: lo >> (8 * (7 - i)))
        }
        b[6] = (b[6] & 0x0F) | 0x80  // version 8 (custom)
        b[8] = (b[8] & 0x3F) | 0x80  // variant 0b10
        return UUID(
            uuid: (
                b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
            ))
    }

    /// `date` quantised to whole milliseconds since the reference date.
    ///
    /// An id derived from a `Date` must be immune to a floating-point ULP: two runs
    /// that place a crossing a hair apart must still hash equal. Milliseconds are far
    /// finer than any real distinction between events — a flight cannot have two
    /// horizon crossings within a millisecond of each other — yet coarse enough to
    /// absorb bisection round-off. On a given build the finder's arithmetic is already
    /// bit-reproducible, so this mainly guards against cross-build / cross-platform
    /// drift; the vanishing chance of two runs straddling a millisecond boundary is
    /// the price of that robustness.
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSinceReferenceDate * 1000).rounded())
    }

    // MARK: - Private

    /// FNV-1a, 64-bit, with the standard offset basis and prime.
    private static func fnv1a64(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325  // FNV-1a 64-bit offset basis
        let prime: UInt64 = 0x0000_0100_0000_01b3  // FNV-1a 64-bit prime
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* prime }
        return hash
    }
}
