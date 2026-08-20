import Foundation

/// The total depression of the sunset threshold below the astronomical horizon, as
/// a function of the observer's altitude — the horizon **dip plus** the standard
/// horizontal atmospheric refraction, returned as a single quantity.
///
/// ## Why one quantity, not dip alone
///
/// The finder needs the full depression of the visible, refracted horizon below the
/// astronomical horizon; dip and horizontal refraction are the two terms that make
/// it up. They are modelled together, and deliberately so: **no observation can
/// separate them.** A sighting from the flight deck constrains only where the Sun's
/// limb meets the visible horizon — that is, their sum. Nothing an observer can
/// measure decides whether a discrepancy was "dip was wrong" or "refraction at
/// altitude was wrong". So a model calibrated against real flight-deck observations
/// (which we intend to add) can only ever fit the sum. Exposing dip alone through
/// this protocol would invite a fitted model to absorb refraction error silently
/// into a number labelled "dip". The protocol is therefore the sum, and that sum is
/// the one uncertain scalar the finder needs: `altitude → depression`.
///
/// ## Why it is genuinely uncertain
///
/// The depression is **not** resolvable from first principles for a ray that grazes
/// the horizon from cruise altitude:
///
/// - the pure geometric dip `acos(R / (R + h))` assumes a vacuum;
/// - the standard terrestrial dip `1.76·√h′` arcminutes (h′ in metres) folds in a
///   refraction coefficient calibrated for a near-surface observer, whose grazing
///   ray spends its whole path in dense air — unlike a ray leaving the aircraft at
///   altitude, which spends most of its path in thin air.
///
/// The two conformers below differ **only** in how the observer-to-horizon ray is
/// treated (geometric versus terrestrial-refraction corrected); both add the same
/// standard horizontal refraction on top. Their dip terms disagree by ~0.30° at
/// FL390 (≈ two minutes of mid-latitude timing), and the truth lies somewhere
/// between. The finder bounds its answer by that disagreement, and a calibrated
/// empirical model — fitted against real observations — can be added later as a
/// third conformer with no change to this interface.
///
/// ## What stays unmodelled
///
/// The standard 34-arcminute horizontal refraction added here is calibrated for a
/// **surface** observer, whose grazing ray lies wholly in dense air. A ray that
/// reaches cruise altitude traverses a different geometry — most of its path is in
/// thin air — so the true horizontal refraction there is not this number. That
/// residual is **not** represented in the width of the model interval: it is folded
/// into the same summed quantity a calibrated empirical model will later fit. Its
/// order of magnitude is a few tenths of a degree — comparable to the dip band
/// itself. It is recorded here deliberately, not resolved: only an observation can
/// pin it down, and an observation can only ever constrain the sum.
public protocol HorizonDepressionModel: Sendable {
    /// A short, stable identifier for reports (e.g. `"geometric"`).
    var name: String { get }

    /// Total depression of the sunset threshold below the astronomical horizon, in
    /// degrees — horizon dip plus standard horizontal refraction — for an observer at
    /// `altitudeInMeters`. Non-negative; at the surface it reduces to the horizontal
    /// refraction alone (dip is zero there).
    func depressionDegrees(altitudeInMeters: Double) -> Double
}

/// The standard horizontal atmospheric refraction (~34′ ≈ 0.567°): the lift of a
/// grazing ray for a surface observer in a standard atmosphere. Common to both
/// models below — they differ only in the dip term — so it shifts the threshold
/// without widening the interval between them. See ``HorizonDepressionModel`` for
/// why this surface-calibrated value is only an approximation at cruise altitude.
private let standardHorizontalRefractionDegrees =
    SolarEphemeris.refraction(trueAltitudeDegrees: 0.0)

/// Geometric horizon depression: the vacuum dip `acos(R / (R + h))` plus the
/// standard horizontal refraction.
///
/// The dip term is the vacuum depression of the tangent line from the observer to
/// the Earth's limb — no atmosphere along the observer-to-horizon ray. It is the
/// **larger** dip of the two standard models (3.497° at FL390), because refraction
/// bends a real grazing ray downward and lets the observer see slightly past the
/// geometric tangent — an effect the refracted model captures and this one omits.
public struct GeometricHorizonDepression: HorizonDepressionModel {
    public let name = "geometric"

    public init() {}

    public func depressionDegrees(altitudeInMeters: Double) -> Double {
        let height = max(0.0, altitudeInMeters)
        let radius = SphericalGeodesy.earthRadius
        // Clamp the ratio at 1 so h = 0 gives acos(1) = 0 exactly, never a NaN from
        // a value nudged just above 1 by rounding.
        let ratio = min(1.0, radius / (radius + height))
        let dip = acos(ratio) * 180.0 / .pi
        return dip + standardHorizontalRefractionDegrees
    }
}

/// Terrestrial-refraction-corrected horizon depression: the standard dip
/// `1.76·√h′` arcminutes (`h′` in metres) plus the standard horizontal refraction.
///
/// The dip term is the classical nautical/aviation formula, which bakes in
/// atmospheric refraction of the grazing horizon ray for a **near-surface**
/// observer. It is the **smaller** dip of the two models (3.198° at FL390) precisely
/// because that refraction lifts the apparent horizon. Its refraction coefficient is
/// calibrated for dense low-altitude air, so at cruise it is a lower bound on the dip
/// rather than a truth — see ``HorizonDepressionModel``.
public struct RefractedHorizonDepression: HorizonDepressionModel {
    public let name = "standard-refraction"

    public init() {}

    public func depressionDegrees(altitudeInMeters: Double) -> Double {
        let height = max(0.0, altitudeInMeters)
        let arcminutes = 1.76 * height.squareRoot()
        let dip = arcminutes / 60.0
        return dip + standardHorizontalRefractionDegrees
    }
}
