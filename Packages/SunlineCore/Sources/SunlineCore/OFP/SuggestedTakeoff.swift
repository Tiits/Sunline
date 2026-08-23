import Foundation

/// Which of the OFP's three disagreeing block-time bases a takeoff was derived from.
///
/// The OFP prints scheduled, estimated, and ATC-plan block times that genuinely
/// disagree (see ``OFPHeaderParser``); none is authoritative. The app prefills the
/// takeoff from the scheduled base but lets the crew — who know which one reality
/// followed — switch bases in one tap.
public enum OFPTimeBaseKind: String, Sendable, Hashable, Codable, CaseIterable {
    case scheduled
    case estimated
    case atc
}

/// A takeoff instant derived from one OFP time base: the computed brake-release
/// `Date` (off-block + taxi-out) with the printed off-block string that produced it.
///
/// All available bases are **persisted** on a saved flight, not just the chosen one.
/// The three are evidence about the flight: once an observation log exists, the
/// question "which base best predicted the real event?" is only answerable if every
/// candidate survived — keeping the chosen one alone would discard the comparison.
public struct SuggestedTakeoff: Sendable, Hashable, Codable, Identifiable {
    public var base: OFPTimeBaseKind
    /// Computed brake-release instant (off-block + taxi-out), UTC.
    public var takeoff: Date
    /// The off-block/EOBT string exactly as the OFP printed it (`01.45z`, `0225`),
    /// retained as the printed evidence behind ``takeoff``.
    public var offBlockRaw: String

    public var id: OFPTimeBaseKind { base }

    public init(base: OFPTimeBaseKind, takeoff: Date, offBlockRaw: String) {
        self.base = base
        self.takeoff = takeoff
        self.offBlockRaw = offBlockRaw
    }
}
