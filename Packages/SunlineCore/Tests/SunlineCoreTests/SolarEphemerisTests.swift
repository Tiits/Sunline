import Foundation
import Testing

@testable import SunlineCore

/// Validation of the compact Meeus / NOAA solar series in `SolarEphemeris`
/// against an independent Skyfield/DE421 reference fixture, plus targeted checks
/// of the individual building blocks.
///
/// The fixture tests are deliberately written as **regression detectors**: the
/// tolerances are set just above the deviations actually measured against
/// Skyfield (see the constants below and the measured numbers quoted there), so
/// a future change that degrades accuracy trips the test, while the known
/// truncation floor of the series does not.
@Suite("SolarEphemeris")
struct SolarEphemerisTests {

    // MARK: - Fixture model

    private struct Fixture: Decodable {
        struct Meta: Decodable {
            let skyfieldVersion: String
            let ephemerisKernel: String
        }
        struct AltAz: Decodable {
            let location: String
            let latitudeDeg: Double
            let longitudeDeg: Double
            let utc: String
            let elevationDeg: Double
            let azimuthDeg: Double
        }
        struct Ephemeris: Decodable {
            let utc: String
            let declinationDeg: Double
            let rightAscensionDeg: Double
            let equationOfTimeMin: Double
            let distanceAu: Double
        }
        let metadata: Meta
        let altaz: [AltAz]
        let ephemeris: [Ephemeris]
    }

    private static let fixture: Fixture = {
        guard
            let url = Bundle.module.url(
                forResource: "solar_reference", withExtension: "json", subdirectory: "Fixtures")
                ?? Bundle.module.url(forResource: "solar_reference", withExtension: "json")
        else {
            fatalError("solar_reference.json fixture not found in test bundle")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // swift-format-ignore
        return try! decoder.decode(Fixture.self, from: try! Data(contentsOf: url))
    }()

    /// Parse a fixed `YYYY-MM-DDTHH:MM:SSZ` UTC timestamp without a shared
    /// (non-`Sendable`) formatter. Splitting on the non-digit separators yields
    /// `[year, month, day, hour, minute, second]`.
    private static func parseUTC(_ string: String) -> Date {
        let fields = string.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard fields.count == 6 else {
            fatalError("could not parse UTC timestamp: \(string)")
        }
        var components = DateComponents()
        components.year = fields[0]
        components.month = fields[1]
        components.day = fields[2]
        components.hour = fields[3]
        components.minute = fields[4]
        components.second = fields[5]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: components) else {
            fatalError("could not build date from: \(string)")
        }
        return date
    }

    // MARK: - Deviation tolerances (measured against Skyfield 1.55 / DE421)
    //
    // "max" is the worst |deviation| over every fixture row; "bias" is the
    // |mean signed deviation|. Every bound is set just above the value actually
    // measured (see the numbers below), so the known truncation floor passes
    // while any regression trips. The measurement uses a multi-year fixture so
    // the quasi-periodic truncation error averages out and a residual mean is
    // meaningful.
    //
    // Measured (skyfield 1.55 / de421.bsp; regenerate the fixture and re-read
    // the summary the tests print if you change the series):
    //   elevation   max ≈ 0.0160°  bias ≈ +0.0021°
    //   azimuth¹    max ≈ 0.0136°  bias ≈ −0.0003°    (on-sky, Δaz·cos elev)
    //   declination max ≈ 0.0027°  bias ≈ +0.0002°
    //   right asc.  max ≈ 0.0097°  bias ≈ +0.0024°
    //   eq. of time max ≈ 3.3 s    bias ≈ −0.48 s
    //
    // Two biases are real and expected, not regressions:
    //   * Elevation bias (+0.002°): the module is geocentric, the reference is
    //     topocentric, so the ~8.8″ solar parallax lifts our elevation slightly.
    //   * Right-ascension bias (+0.002°) and the matching equation-of-time bias
    //     (−0.48 s): the compact series carries an inherent ~+7″ (≈0.002°)
    //     constant offset in ecliptic longitude relative to DE421. It is not a
    //     coding slip — every constant matches Meeus and the declination mean is
    //     ~0 — but the price of omitting the VSOP87 periodic terms. EoT ≈ L0 − α,
    //     so the same longitude offset shows up there as ~−0.5 s.
    // Declination and the on-sky azimuth keep near-zero bias, so they remain
    // sharp regression detectors.
    //
    // ¹ Azimuth is singular at the zenith: Δaz grows as 1/cos(elev), so a raw
    //   degree comparison there is meaningless. The on-sky component Δaz·cos elev
    //   is well conditioned everywhere and is the primary check; a raw-azimuth
    //   check is kept where the Sun is well clear of the zenith.
    private static let elevationMaxDeg = 0.02
    private static let elevationBiasDeg = 0.004
    private static let azimuthMaxDeg = 0.02
    private static let azimuthBiasDeg = 0.002
    private static let azimuthRawMaxDeg = 0.02
    private static let declinationMaxDeg = 0.006
    private static let declinationBiasDeg = 0.0006
    private static let rightAscensionMaxDeg = 0.012
    private static let rightAscensionBiasDeg = 0.004
    private static let equationOfTimeMaxSeconds = 5.0
    private static let equationOfTimeBiasSeconds = 1.0

    /// Raw azimuth is only compared where the Sun is at least this far from the
    /// zenith, so the 1/cos(elev) singularity does not dominate.
    private static let azimuthWellConditionedElevationDeg = 50.0

    // The operational regime: Sunline only ever reads azimuth at sunrise/sunset
    // elevations (around −4°), where the zenith singularity is irrelevant and a
    // raw azimuth comparison is the right check. This is a regression detector,
    // not a correctness bound — 0.0136° is 49″ and the app shows bearing in whole
    // degrees. Three assertions bracket it (measured skyfield 1.55 / de421.bsp,
    // |elev| < 10°): global max 0.0136°, |lat| ≤ 60° max 0.0107°, global mean
    // |dev| 0.0050°.
    //
    // Why the high-latitude tail is larger: near the horizon the Sun's diurnal
    // path meets the horizon at roughly (90 − |lat|)°, so a position error
    // perpendicular to that path is amplified into azimuth by ~1/sin(90 − |lat|).
    // At |lat| = 70° that factor is ~3, which lifts the 0.005° baseline to the
    // observed 0.014°. This is conditioning of the azimuth coordinate, not a loss
    // of accuracy — the underlying position error is unchanged (parallax-free
    // decomposition shows parallax contributes ≤0.0001° near the horizon). The
    // global mean |dev| is the sharp regressor: a systematic degradation moves it
    // long before it moves the max.
    private static let azimuthNearHorizonElevationDeg = 10.0
    private static let azimuthNearHorizonMaxDeg = 0.015  // all rows; just above the 0.0136° floor
    private static let azimuthNearHorizonMeanAbsDeg = 0.007  // all rows; measured 0.0050°
    // A round cut, not a clean regime edge — the amplification is already ~2× at
    // 60°. The bound is set just above the measured floor, not to force 0.010°.
    private static let azimuthNearHorizonMidLatitudeDeg = 60.0
    private static let azimuthNearHorizonMidLatitudeMaxDeg = 0.012  // |lat| ≤ 60°; measured 0.0107°

    // MARK: - Fixture: geocentric ephemeris (no parallax confound)

    @Test("Geocentric declination, right ascension and equation of time vs Skyfield")
    func ephemerisMatchesReference() {
        var declination = Deviations()
        var rightAscension = Deviations()
        var equationOfTime = Deviations()  // in seconds of time

        for row in Self.fixture.ephemeris {
            let date = Self.parseUTC(row.utc)
            let coords = SolarEphemeris.coordinates(on: date)
            declination.add(signedDifference(coords.declination, row.declinationDeg))
            rightAscension.add(signedDifference(coords.rightAscension, row.rightAscensionDeg))
            equationOfTime.add((coords.equationOfTime - row.equationOfTimeMin) * 60.0)
        }

        print(
            """
            [SolarEphemeris] ephemeris vs Skyfield \(Self.fixture.metadata.skyfieldVersion) \
            / \(Self.fixture.metadata.ephemerisKernel), \(Self.fixture.ephemeris.count) rows:
              declination  max=\(declination.formattedMax)°  bias=\(declination.formattedBias)°
              right asc.   max=\(rightAscension.formattedMax)°  bias=\(rightAscension.formattedBias)°
              eq. of time  max=\(equationOfTime.formattedMax)s  bias=\(equationOfTime.formattedBias)s
            """
        )

        #expect(declination.maxAbsolute < Self.declinationMaxDeg)
        #expect(abs(declination.meanSigned) < Self.declinationBiasDeg)
        #expect(rightAscension.maxAbsolute < Self.rightAscensionMaxDeg)
        #expect(abs(rightAscension.meanSigned) < Self.rightAscensionBiasDeg)
        #expect(equationOfTime.maxAbsolute < Self.equationOfTimeMaxSeconds)
        #expect(abs(equationOfTime.meanSigned) < Self.equationOfTimeBiasSeconds)
    }

    // MARK: - Fixture: topocentric elevation and azimuth

    @Test("Geometric elevation and azimuth vs Skyfield across the globe and year")
    func elevationAndAzimuthMatchReference() {
        var elevation = Deviations()
        var azimuthOnSky = Deviations()  // Δaz·cos(elev): the well-conditioned on-sky error
        var azimuthRaw = Deviations()  // raw Δaz where the Sun is well clear of the zenith
        var azimuthNearHorizon = Deviations()  // raw Δaz in the sunrise/sunset operating regime
        var azimuthNearHorizonMidLatitude = Deviations()  // …restricted to |lat| ≤ 60°

        for row in Self.fixture.altaz {
            let coordinate = Coordinate(latitude: row.latitudeDeg, longitude: row.longitudeDeg)
            let date = Self.parseUTC(row.utc)
            let position = SolarEphemeris.position(at: coordinate, date: date)

            elevation.add(position.altitude - row.elevationDeg)

            let azimuthError = signedDifference(position.azimuth, row.azimuthDeg)
            azimuthOnSky.add(azimuthError * cos(row.elevationDeg * .pi / 180.0))
            if abs(row.elevationDeg) < Self.azimuthWellConditionedElevationDeg {
                azimuthRaw.add(azimuthError)
            }
            if abs(row.elevationDeg) < Self.azimuthNearHorizonElevationDeg {
                azimuthNearHorizon.add(azimuthError)
                if abs(row.latitudeDeg) <= Self.azimuthNearHorizonMidLatitudeDeg {
                    azimuthNearHorizonMidLatitude.add(azimuthError)
                }
            }
        }

        print(
            """
            [SolarEphemeris] alt/az vs Skyfield, \(Self.fixture.altaz.count) rows:
              elevation          max=\(elevation.formattedMax)°  bias=\(elevation.formattedBias)°
              azimuth on-sky     max=\(azimuthOnSky.formattedMax)°  bias=\(azimuthOnSky.formattedBias)°
              azimuth raw        max=\(azimuthRaw.formattedMax)° (|elev|<\
            \(Int(Self.azimuthWellConditionedElevationDeg))°, \(azimuthRaw.count) rows)
              azimuth |elev|<\(Int(Self.azimuthNearHorizonElevationDeg))°  max=\
            \(azimuthNearHorizon.formattedMax)°  meanAbs=\(azimuthNearHorizon.formattedMeanAbs)° \
            (\(azimuthNearHorizon.count) rows, operational regime)
              azimuth |elev|<\(Int(Self.azimuthNearHorizonElevationDeg))° & |lat|≤\
            \(Int(Self.azimuthNearHorizonMidLatitudeDeg))°  max=\
            \(azimuthNearHorizonMidLatitude.formattedMax)° (\(azimuthNearHorizonMidLatitude.count) rows)
            """
        )

        #expect(elevation.maxAbsolute < Self.elevationMaxDeg)
        #expect(abs(elevation.meanSigned) < Self.elevationBiasDeg)
        #expect(azimuthOnSky.maxAbsolute < Self.azimuthMaxDeg)
        #expect(abs(azimuthOnSky.meanSigned) < Self.azimuthBiasDeg)
        #expect(azimuthRaw.maxAbsolute < Self.azimuthRawMaxDeg)
        // Near-horizon (sunrise/sunset) raw azimuth: the regime Sunline uses. See
        // the tolerance comment above for the three bounds and the reasoning.
        #expect(azimuthNearHorizon.maxAbsolute < Self.azimuthNearHorizonMaxDeg)
        #expect(azimuthNearHorizon.meanAbsolute < Self.azimuthNearHorizonMeanAbsDeg)
        #expect(
            azimuthNearHorizonMidLatitude.maxAbsolute < Self.azimuthNearHorizonMidLatitudeMaxDeg)
    }

    // MARK: - Targeted checks

    @Test("Julian Day: J2000.0 and the Unix epoch")
    func julianDayKnownValues() {
        let j2000 = Self.parseUTC("2000-01-01T12:00:00Z")
        #expect(abs(SolarEphemeris.julianDay(j2000) - 2_451_545.0) < 1e-6)

        let unixEpoch = Date(timeIntervalSince1970: 0)
        #expect(abs(SolarEphemeris.julianDay(unixEpoch) - 2_440_587.5) < 1e-9)

        // One Julian century past J2000.0 is exactly 36525 days.
        let j2100 = j2000.addingTimeInterval(36_525.0 * 86_400.0)
        #expect(
            abs(SolarEphemeris.julianCentury(julianDay: SolarEphemeris.julianDay(j2100)) - 1.0)
                < 1e-9)
    }

    @Test("Equation of time reaches its early-November and mid-February extremes")
    func equationOfTimeExtremes() {
        let earlyNovember = SolarEphemeris.equationOfTime(on: Self.parseUTC("2025-11-03T12:00:00Z"))
        let midFebruary = SolarEphemeris.equationOfTime(on: Self.parseUTC("2025-02-11T12:00:00Z"))
        #expect(abs(earlyNovember - 16.4) < 0.3)
        #expect(abs(midFebruary - (-14.2)) < 0.3)
    }

    @Test("Declination approaches ±23.44° at the solstices")
    func declinationAtSolstices() {
        let june = SolarEphemeris.declination(on: Self.parseUTC("2025-06-21T04:00:00Z"))
        let december = SolarEphemeris.declination(on: Self.parseUTC("2025-12-21T16:00:00Z"))
        #expect(abs(june - 23.44) < 0.05)
        #expect(abs(december - (-23.44)) < 0.05)
    }

    @Test("Semi-diameter stays in range and is larger near perihelion than aphelion")
    func semiDiameterRangeAndSeasonalVariation() {
        let perihelion = SolarEphemeris.semiDiameter(on: Self.parseUTC("2025-01-04T00:00:00Z"))
        let aphelion = SolarEphemeris.semiDiameter(on: Self.parseUTC("2025-07-04T00:00:00Z"))
        // Arcminutes for readability against the documented 15.7′–16.3′ range.
        #expect(perihelion * 60.0 > 16.2 && perihelion * 60.0 < 16.35)
        #expect(aphelion * 60.0 > 15.68 && aphelion * 60.0 < 15.8)
        #expect(perihelion > aphelion)

        // Cross-check the modelled distance against Skyfield's distance for every
        // ephemeris row: SD = 959.63″ / R.
        var maxArcsecDifference = 0.0
        for row in Self.fixture.ephemeris {
            let modelled = SolarEphemeris.semiDiameter(on: Self.parseUTC(row.utc)) * 3600.0
            let reference = 959.63 / row.distanceAu
            maxArcsecDifference = max(maxArcsecDifference, abs(modelled - reference))
        }
        #expect(maxArcsecDifference < 0.1)  // < 0.1″ ⇒ Earth–Sun distance agrees well
    }

    @Test(
        "Refraction is positive, lifts the horizon by about half a degree, and shrinks with altitude"
    )
    func refractionBehaviour() {
        let atHorizon = SolarEphemeris.refraction(trueAltitudeDegrees: 0.0)
        // Standard horizontal refraction is ~34′ ≈ 0.57°.
        #expect(atHorizon > 0.45 && atHorizon < 0.65)
        #expect(SolarEphemeris.refraction(trueAltitudeDegrees: 45.0) < atHorizon)
        #expect(SolarEphemeris.refraction(trueAltitudeDegrees: 90.0) < 0.01)
    }

    @Test("Azimuth is continuous and in range as the Sun crosses due north")
    func azimuthContinuousAcrossNorthBoundary() {
        // High-Arctic midnight Sun near longitude 0: around 00 UTC the Sun swings
        // through due north (azimuth through 360/0).
        let coordinate = Coordinate(latitude: 78.0, longitude: 0.0)
        let start = Self.parseUTC("2025-06-20T22:00:00Z")

        var previous = SolarEphemeris.azimuth(at: coordinate, date: start)
        var maxStep = 0.0
        var crossedNorth = false
        for minute in 1...240 {
            let date = start.addingTimeInterval(Double(minute) * 60.0)
            let azimuth = SolarEphemeris.azimuth(at: coordinate, date: date)
            #expect(azimuth >= 0.0 && azimuth < 360.0)
            let step = abs(signedDifference(azimuth, previous))
            maxStep = max(maxStep, step)
            if (previous > 270 && azimuth < 90) || (previous < 90 && azimuth > 270) {
                crossedNorth = true
            }
            previous = azimuth
        }
        // A real 360→0 wrap would show as a ~360° naive jump; the wrap-aware step
        // stays tiny, proving continuity rather than a discontinuity.
        #expect(crossedNorth)
        #expect(maxStep < 1.0)
    }

    @Test("The subsolar point sees the Sun at the zenith, across a spread of dates")
    func subsolarPointIsAtTheZenith() {
        // A self-consistency check the module could not previously make: the Sun's
        // elevation, computed by the existing machinery at the computed subsolar point,
        // must be 90°. Declination and hour angle both vary across this spread of
        // seasons and times of day, so a sign slip or a stale term in either the
        // subsolar longitude or the elevation would break it somewhere.
        let stamps = [
            "2021-03-20T00:00:00Z", "2021-06-21T06:00:00Z", "2021-09-23T12:00:00Z",
            "2021-12-21T18:00:00Z", "2022-02-11T09:30:00Z", "2022-08-18T21:15:00Z",
            "2023-01-04T03:45:00Z", "2023-07-04T14:20:00Z", "2024-06-20T23:05:00Z",
            "2025-05-10T11:11:00Z", "2026-05-10T16:40:00Z", "2026-12-21T07:55:00Z",
        ]
        var worst = 0.0
        for stamp in stamps {
            let date = Self.parseUTC(stamp)
            let subsolar = SolarEphemeris.subsolarPoint(on: date)
            let elevation = SolarEphemeris.elevation(at: subsolar, date: date)
            worst = max(worst, abs(90.0 - elevation))
        }
        print("[SolarEphemeris] subsolar zenith: worst |90° − elevation| = \(worst)°")
        // Self-consistent, so the floor is numerical, not the ~0.016° series error:
        // the subsolar solve zeroes the hour angle exactly and φ = δ there, leaving
        // only the asin(≈1) rounding near the zenith. Measured worst ≈ 3e-6°; bounded
        // just above it.
        #expect(worst < 1e-5)
    }

    @Test("Polar night and midnight Sun yield finite elevations, never NaN")
    func polarCasesAreFinite() {
        let arctic = Coordinate(latitude: 80.0, longitude: 0.0)

        // Arctic midwinter: the Sun never rises.
        for hour in 0..<24 {
            let date = Self.parseUTC(String(format: "2025-12-21T%02d:00:00Z", hour))
            let elevation = SolarEphemeris.elevation(at: arctic, date: date)
            #expect(elevation.isFinite)
            #expect(elevation < 0.0)
        }

        // Arctic midsummer: the Sun never sets.
        for hour in 0..<24 {
            let date = Self.parseUTC(String(format: "2025-06-21T%02d:00:00Z", hour))
            let elevation = SolarEphemeris.elevation(at: arctic, date: date)
            #expect(elevation.isFinite)
            #expect(elevation > 0.0)
        }

        // Exactly at the North Pole the elevation equals the declination all day
        // and the azimuth stays finite despite the coordinate singularity.
        let pole = Coordinate(latitude: 90.0, longitude: 0.0)
        let noon = Self.parseUTC("2025-06-21T12:00:00Z")
        #expect(
            abs(
                SolarEphemeris.elevation(at: pole, date: noon)
                    - SolarEphemeris.declination(on: noon))
                < 1e-6)
        #expect(SolarEphemeris.azimuth(at: pole, date: noon).isFinite)
    }
}

// MARK: - Deviation bookkeeping

/// Smallest signed difference `a − b` for angles in degrees, wrapped to
/// `-180...180` so quantities near the 0/360 seam (azimuth, right ascension)
/// compare correctly.
private func signedDifference(_ a: Double, _ b: Double) -> Double {
    var difference = (a - b).truncatingRemainder(dividingBy: 360.0)
    if difference > 180.0 {
        difference -= 360.0
    } else if difference < -180.0 {
        difference += 360.0
    }
    return difference
}

/// Running max-absolute, mean-signed and mean-absolute accumulator over a stream
/// of signed deviations.
private struct Deviations {
    private(set) var count = 0
    private(set) var maxAbsolute = 0.0
    private var sum = 0.0
    private var sumAbsolute = 0.0

    mutating func add(_ signed: Double) {
        count += 1
        sum += signed
        sumAbsolute += abs(signed)
        maxAbsolute = max(maxAbsolute, abs(signed))
    }

    var meanSigned: Double { count == 0 ? 0.0 : sum / Double(count) }
    var meanAbsolute: Double { count == 0 ? 0.0 : sumAbsolute / Double(count) }
    var formattedMax: String { String(format: "%.5f", maxAbsolute) }
    var formattedBias: String { String(format: "%+.5f", meanSigned) }
    var formattedMeanAbs: String { String(format: "%.5f", meanAbsolute) }
}
