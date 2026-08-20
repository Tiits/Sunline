import Foundation

/// The dip of the visible horizon below the astronomical horizon, as a function
/// of the observer's altitude.
///
/// Dip is the single genuinely uncertain term in the sunrise/sunset threshold
/// `-(dip + refraction + semiDiameter)`, and it is **not** resolvable from first
/// principles for a ray that grazes the horizon from cruise altitude:
///
/// - the pure geometric depression `acos(R / (R + h))` assumes a vacuum;
/// - the standard terrestrial dip `1.76·√h′` arcminutes (h′ in metres) folds in a
///   refraction coefficient calibrated for a near-surface observer, whose grazing
///   ray spends its whole path in dense air — unlike a ray leaving the aircraft at
///   altitude, which spends most of its path in thin air.
///
/// At FL390 the two disagree by ~0.30° (≈ two minutes of mid-latitude timing), and
/// the truth lies somewhere between. So this stays a protocol with **both** models
/// behind it, the event finder bounds its answer by the disagreement, and a
/// calibrated empirical model — fitted against real flight-deck observations —
/// can be added later as a third conformer with no change here: the one uncertain
/// scalar the finder needs is exactly `altitude → dip`.
public protocol HorizonDipModel: Sendable {
    /// A short, stable identifier for reports (e.g. `"geometric"`).
    var name: String { get }

    /// Depression of the visible horizon below the astronomical horizon, in
    /// degrees, for an observer at `altitudeInMeters`. Non-negative, and zero at
    /// or below the surface.
    func dipDegrees(altitudeInMeters: Double) -> Double
}

/// Pure geometric horizon dip: `acos(R / (R + h))`, with `R` the mean Earth radius.
///
/// This is the vacuum depression of the tangent line from the observer to the
/// Earth's limb — no atmosphere. It is the **larger** of the two standard models
/// (3.497° at FL390), because refraction bends the grazing ray downward and lets
/// the observer see slightly past the geometric tangent, which the refracted model
/// captures and this one omits.
public struct GeometricHorizonDip: HorizonDipModel {
    public let name = "geometric"

    public init() {}

    public func dipDegrees(altitudeInMeters: Double) -> Double {
        let height = max(0.0, altitudeInMeters)
        let radius = SphericalGeodesy.earthRadius
        // Clamp the ratio at 1 so h = 0 gives acos(1) = 0 exactly, never a NaN from
        // a value nudged just above 1 by rounding.
        let ratio = min(1.0, radius / (radius + height))
        return acos(ratio) * 180.0 / .pi
    }
}

/// Standard terrestrial horizon dip: `1.76·√h′` arcminutes, `h′` in metres.
///
/// The classical nautical/aviation dip formula, which bakes in atmospheric
/// refraction of the grazing horizon ray for a **near-surface** observer. It is
/// the **smaller** of the two models (3.198° at FL390) precisely because that
/// refraction lifts the apparent horizon. Its refraction coefficient is calibrated
/// for dense low-altitude air, so at cruise it is a lower bound rather than a
/// truth — see ``HorizonDipModel``.
public struct RefractedHorizonDip: HorizonDipModel {
    public let name = "standard-refraction"

    public init() {}

    public func dipDegrees(altitudeInMeters: Double) -> Double {
        let height = max(0.0, altitudeInMeters)
        let arcminutes = 1.76 * height.squareRoot()
        return arcminutes / 60.0
    }
}
