import Foundation

// MARK: - Series choice and accuracy (read before editing)
//
// This module computes the Sun's geocentric position with the compact
// "low-accuracy" solar series from Jean Meeus, *Astronomical Algorithms*
// (2nd ed., 1998) — chiefly chapters 25 (solar coordinates), 22 (obliquity /
// nutation), 28 (equation of time), 13 (horizontal coordinates) and 16
// (refraction). It is the same series the NOAA Solar Calculator uses.
//
// Accuracy: the geometric-mean-longitude + equation-of-center series carries
// the two-body Keplerian motion of the Earth but omits the planetary and lunar
// periodic perturbations of Earth's heliocentric longitude. Meeus documents the
// resulting error in the Sun's apparent longitude as under ~0.01°, which
// propagates to a comparable bound in declination, right ascension and
// elevation. The measured deviations against a Skyfield/DE421 reference are
// recorded in `SolarEphemerisTests`.
//
// Why not better: reaching ~0.001° would require a truncated VSOP87 series
// (hundreds of coefficients) or the full NREL SPA. That is a deliberate
// accuracy-vs-readability decision. This module is meant to be read and checked
// line-by-line against Meeus, and ~0.01° of solar-position error is orders of
// magnitude smaller than the horizon-dip correction and the flight-plan ETAs
// that dominate the end-to-end error budget. Keep the compact series.
//
// Frame note — elevation is GEOCENTRIC. `elevation` / `position` give the Sun's
// altitude as seen from the Earth's centre, not from the observer on the
// surface. Against a surface (topocentric) observer this reads about +0.002°
// high near the horizon: that is the solar horizontal parallax (8.794″ · cos of
// the elevation), and it is real and deliberate. It sits ~two orders of
// magnitude below the horizon-dip uncertainty that dominates the sunrise/sunset
// problem, so it must NOT be "corrected" here — observer geometry (parallax,
// horizon dip, height) belongs to the caller, not to a solar-position type.
//
// Conventions:
//   * all public angles are in DEGREES; the equation of time is in MINUTES of
//     time; distances are in AU;
//   * time is UTC on the way in and internally;
//   * INVARIANT — every radian-valued local is suffixed `Rad`, with no
//     exceptions. A degree/radian slip is the classic way a Meeus port goes
//     wrong; the suffix makes each such mix-up visible at the point of use.

/// The Sun's geocentric apparent position at an instant, independent of the
/// observer's location on Earth.
public struct SolarCoordinates: Sendable, Hashable {
    /// Apparent declination (of date), in degrees.
    public var declination: Double

    /// Apparent right ascension (of date), in degrees, normalised to `0..<360`.
    public var rightAscension: Double

    /// Equation of time (apparent minus mean solar time), in minutes of time.
    public var equationOfTime: Double

    /// Earth–Sun distance (radius vector), in AU.
    public var distanceAU: Double

    public init(
        declination: Double,
        rightAscension: Double,
        equationOfTime: Double,
        distanceAU: Double
    ) {
        self.declination = declination
        self.rightAscension = rightAscension
        self.equationOfTime = equationOfTime
        self.distanceAU = distanceAU
    }
}

/// Solar position from first principles (compact Meeus / NOAA series). Stateless
/// namespace of pure functions; trivially `Sendable`.
public enum SolarEphemeris {

    // MARK: - Julian Day and time scales

    /// Julian Day for `date`, treated as the UT calendar instant (Meeus eq.
    /// 7.1). Leap seconds are ignored, matching POSIX time. The Unix epoch
    /// 1970-01-01T00:00:00Z is JD 2440587.5, so J2000.0
    /// (2000-01-01T12:00:00Z) maps to exactly 2451545.0.
    public static func julianDay(_ date: Date) -> Double {
        2_440_587.5 + date.timeIntervalSince1970 / 86_400.0
    }

    /// Julian centuries of 36525 days from the J2000.0 epoch, for a given Julian
    /// Day (Meeus eq. 25.1). Pure: the result is in whatever time scale the
    /// supplied `julianDay` is.
    public static func julianCentury(julianDay: Double) -> Double {
        (julianDay - 2_451_545.0) / 36_525.0
    }

    /// Approximate ΔT = TT − UT, in seconds, using the Espenak & Meeus
    /// polynomial for the 2005–2050 interval (Meeus ch. 10 covers ΔT). Good to
    /// a few seconds for the current era; a few seconds of ΔT is ~1e-4° of solar
    /// motion, negligible here.
    static func deltaTSeconds(decimalYear: Double) -> Double {
        let t = decimalYear - 2000.0
        return 62.92 + 0.32217 * t + 0.005589 * t * t
    }

    /// Julian centuries in Terrestrial Time from a UTC `Date`. The Sun's
    /// coordinates are a function of TT, so we add ΔT before forming the time
    /// argument used for the ephemeris. (Earth-rotation terms — the hour angle —
    /// keep using UT; see `hourAngle`.)
    static func ephemerisCentury(_ date: Date) -> Double {
        let julianDayUT = julianDay(date)
        let decimalYear = 2000.0 + (julianDayUT - 2_451_545.0) / 365.25
        let julianDayTT = julianDayUT + deltaTSeconds(decimalYear: decimalYear) / 86_400.0
        return julianCentury(julianDay: julianDayTT)
    }

    // MARK: - Location-independent solar coordinates

    /// The Sun's geocentric apparent declination, right ascension, equation of
    /// time and distance at `date`.
    public static func coordinates(on date: Date) -> SolarCoordinates {
        let t = ephemerisCentury(date)

        // Geometric mean longitude of the Sun, L0 (Meeus 25.2), degrees.
        let meanLongitudeDeg =
            normalizeDegrees(280.46646 + 36_000.76983 * t + 0.0003032 * t * t)
        let meanLongitudeRad = meanLongitudeDeg.radians

        // Geometric mean anomaly of the Sun, M (Meeus 25.3), degrees.
        let meanAnomalyDeg = 357.52911 + 35_999.05029 * t - 0.0001537 * t * t
        let meanAnomalyRad = meanAnomalyDeg.radians

        // Eccentricity of the Earth's orbit, e (Meeus 25.4).
        let eccentricity = 0.016708634 - 0.000042037 * t - 0.0000001267 * t * t

        // Sun's equation of center, C (Meeus, ch. 25), degrees.
        let centerDeg =
            (1.914602 - 0.004817 * t - 0.000014 * t * t) * sin(meanAnomalyRad)
            + (0.019993 - 0.000101 * t) * sin(2 * meanAnomalyRad)
            + 0.000289 * sin(3 * meanAnomalyRad)

        // Sun's true longitude ☉ and true anomaly ν (Meeus, ch. 25).
        let trueLongitudeDeg = meanLongitudeDeg + centerDeg
        let trueAnomalyRad = meanAnomalyRad + centerDeg.radians

        // Sun's radius vector R, in AU (Meeus 25.5).
        let distanceAU =
            (1.000001018 * (1 - eccentricity * eccentricity))
            / (1 + eccentricity * cos(trueAnomalyRad))

        // Longitude of the ascending node of the Moon's mean orbit, Ω — the
        // leading nutation argument (Meeus, ch. 25 apparent longitude).
        let omegaDeg = 125.04 - 1_934.136 * t
        let omegaRad = omegaDeg.radians

        // Apparent longitude λ: true longitude corrected for aberration
        // (−0.00569°) and the main term of nutation in longitude
        // (−0.00478·sinΩ) (Meeus, ch. 25).
        let apparentLongitudeRad =
            (trueLongitudeDeg - 0.00569 - 0.00478 * sin(omegaRad)).radians

        // Mean obliquity of the ecliptic ε0 (Meeus 22.2), degrees, then the
        // obliquity corrected for the main nutation-in-obliquity term
        // (Meeus 25.8): ε = ε0 + 0.00256·cosΩ.
        let meanObliquityDeg =
            23.0 + (26.0 + 21.448 / 60.0) / 60.0
            - (46.8150 * t + 0.00059 * t * t - 0.001813 * t * t * t) / 3600.0
        let obliquityRad = (meanObliquityDeg + 0.00256 * cos(omegaRad)).radians

        // Apparent right ascension α (Meeus 25.6) and declination δ (Meeus 25.7).
        let rightAscensionRad =
            atan2(cos(obliquityRad) * sin(apparentLongitudeRad), cos(apparentLongitudeRad))
        let declinationRad = asin(sin(obliquityRad) * sin(apparentLongitudeRad))

        // Equation of time E (Meeus 28.3, Smart's series). The bracket evaluates
        // to radians; ×(180/π) gives degrees and ×4 gives minutes of time
        // (1° = 4 minutes). Positive means the apparent Sun leads the mean Sun.
        let y = tan(obliquityRad / 2.0)
        let ySquared = y * y
        let equationOfTimeRad =
            ySquared * sin(2 * meanLongitudeRad)
            - 2 * eccentricity * sin(meanAnomalyRad)
            + 4 * eccentricity * ySquared * sin(meanAnomalyRad) * cos(2 * meanLongitudeRad)
            - 0.5 * ySquared * ySquared * sin(4 * meanLongitudeRad)
            - 1.25 * eccentricity * eccentricity * sin(2 * meanAnomalyRad)
        let equationOfTimeMinutes = 4.0 * equationOfTimeRad.degrees

        return SolarCoordinates(
            declination: declinationRad.degrees,
            rightAscension: normalizeDegrees(rightAscensionRad.degrees),
            equationOfTime: equationOfTimeMinutes,
            distanceAU: distanceAU
        )
    }

    /// The Sun's apparent declination at `date`, in degrees (convenience).
    public static func declination(on date: Date) -> Double {
        coordinates(on: date).declination
    }

    /// The Sun's apparent right ascension at `date`, in degrees `0..<360`
    /// (convenience).
    public static func rightAscension(on date: Date) -> Double {
        coordinates(on: date).rightAscension
    }

    /// The equation of time at `date`, in minutes of time (convenience).
    public static func equationOfTime(on date: Date) -> Double {
        coordinates(on: date).equationOfTime
    }

    /// The Sun's semi-diameter (angular radius) at `date`, in degrees. It grows
    /// and shrinks with the Earth–Sun distance over the year: about 0.2620°
    /// (15.72′) near aphelion in early July and 0.2716° (16.29′) near perihelion
    /// in early January. From the standard s = 959.63″ / R, R in AU (Meeus,
    /// ch. 55).
    public static func semiDiameter(on date: Date) -> Double {
        let semiDiameterArcseconds = 959.63 / coordinates(on: date).distanceAU
        return semiDiameterArcseconds / 3600.0
    }

    /// The Sun's angular diameter (the full apparent width of the disc) at `date`,
    /// in degrees. About 0.524° near aphelion (early July) to 0.543° near perihelion
    /// (early January). This is the width of the disc itself — the span the Sun's
    /// leading limb sweeps from first to last contact with the horizon — and the
    /// event finder uses it directly to decide when a crossing is no longer a moment.
    public static func angularDiameter(on date: Date) -> Double {
        2.0 * semiDiameter(on: date)
    }

    // MARK: - Subsolar point

    /// The **subsolar point** at `date`: the one place on Earth where the Sun is
    /// directly overhead (elevation 90°). Its latitude is the Sun's declination; its
    /// longitude follows from the Greenwich hour angle and the equation of time —
    /// both already computed in ``coordinates(on:)`` — since the Sun's local hour
    /// angle is zero on the subsolar meridian.
    ///
    /// It is the natural centre of the day/night terminator: elevation at any point is
    /// `90° − (angular distance from here)`, so every point exactly 90° away sees the
    /// Sun on the astronomical horizon, and a map can draw the terminator as a circle
    /// about this point. That same identity means evaluating ``elevation(at:date:)``
    /// here returns 90° to the module's numerical floor — a self-consistency check the
    /// existing machinery could not previously make.
    public static func subsolarPoint(on date: Date) -> Coordinate {
        let coords = coordinates(on: date)
        // Local hour angle H(longitude) = H_greenwich + longitude, so the meridian
        // where H = 0 is at longitude −H_greenwich.
        let greenwichHourAngle = hourAngleDegrees(
            equationOfTimeMinutes: coords.equationOfTime,
            longitudeDeg: 0.0,
            date: date
        )
        return Coordinate(
            latitude: coords.declination,
            longitude: wrap180(-greenwichHourAngle)
        )
    }

    // MARK: - Local (observer-dependent) geometry

    /// The Sun's local hour angle at `coordinate` and `date`, in degrees,
    /// normalised to −180…180 (negative before local solar noon, positive
    /// after).
    ///
    /// Built as mean solar time + equation of time (the NOAA construction),
    /// which is equivalent to LST − α but avoids a separate sidereal-time
    /// series. Mean solar time is a UT quantity, so this is where Earth rotation
    /// (UT), not the ephemeris (TT), drives the result.
    public static func hourAngle(at coordinate: Coordinate, date: Date) -> Double {
        hourAngleDegrees(
            equationOfTimeMinutes: coordinates(on: date).equationOfTime,
            longitudeDeg: coordinate.longitude,
            date: date
        )
    }

    /// The Sun's geometric (airless, unrefracted) elevation at `coordinate` and
    /// `date`, in degrees. Apply `refraction(trueAltitudeDegrees:)` for the
    /// apparent altitude — refraction is intentionally kept out of this value.
    public static func elevation(at coordinate: Coordinate, date: Date) -> Double {
        let coords = coordinates(on: date)
        let hourAngleRad =
            hourAngleDegrees(
                equationOfTimeMinutes: coords.equationOfTime,
                longitudeDeg: coordinate.longitude,
                date: date
            ).radians
        return elevationDegrees(
            declinationDeg: coords.declination,
            latitudeDeg: coordinate.latitude,
            hourAngleRad: hourAngleRad
        )
    }

    /// The Sun's azimuth at `coordinate` and `date`, in degrees true, clockwise
    /// from north (0 = N, 90 = E, 180 = S, 270 = W), normalised to `0..<360`.
    public static func azimuth(at coordinate: Coordinate, date: Date) -> Double {
        let coords = coordinates(on: date)
        let hourAngleRad =
            hourAngleDegrees(
                equationOfTimeMinutes: coords.equationOfTime,
                longitudeDeg: coordinate.longitude,
                date: date
            ).radians
        return azimuthDegrees(
            declinationDeg: coords.declination,
            latitudeDeg: coordinate.latitude,
            hourAngleRad: hourAngleRad
        )
    }

    /// The Sun's geometric position — unrefracted elevation and true azimuth —
    /// at `coordinate` and `date`. Computes the shared solar coordinates once.
    public static func position(at coordinate: Coordinate, date: Date) -> SunPosition {
        let coords = coordinates(on: date)
        let hourAngleRad =
            hourAngleDegrees(
                equationOfTimeMinutes: coords.equationOfTime,
                longitudeDeg: coordinate.longitude,
                date: date
            ).radians
        return SunPosition(
            altitude: elevationDegrees(
                declinationDeg: coords.declination,
                latitudeDeg: coordinate.latitude,
                hourAngleRad: hourAngleRad
            ),
            azimuth: azimuthDegrees(
                declinationDeg: coords.declination,
                latitudeDeg: coordinate.latitude,
                hourAngleRad: hourAngleRad
            )
        )
    }

    // MARK: - Atmosphere (kept separate from position)

    /// Atmospheric refraction to ADD to a geometric (true) altitude to obtain
    /// the apparent altitude, in degrees.
    ///
    /// Uses **Sæmundsson's** formula (Meeus 16.4):
    ///     R = 1.02 / tan(h + 10.3 / (h + 5.11))   arcminutes,
    /// with `h` the true altitude in degrees. Chosen over Bennett's (Meeus 16.3)
    /// precisely because it takes the *true* altitude, which is exactly what
    /// this module produces — so callers convert geometric → apparent directly,
    /// with no iteration. It assumes a standard atmosphere (1010 mbar, 10 °C)
    /// and is valid down to the horizon; below roughly −5° it is meaningless.
    public static func refraction(trueAltitudeDegrees: Double) -> Double {
        let innerRad = (trueAltitudeDegrees + 10.3 / (trueAltitudeDegrees + 5.11)).radians
        let refractionArcminutes = 1.02 / tan(innerRad)
        return refractionArcminutes / 60.0
    }

    // MARK: - Private helpers

    private static func hourAngleDegrees(
        equationOfTimeMinutes: Double,
        longitudeDeg: Double,
        date: Date
    ) -> Double {
        // Minutes of UT elapsed since 00:00 UTC. At 0h UT the Julian Day ends in
        // .5, so (JD + 0.5) has zero fractional part there; at 12h UT it is 0.5.
        let julianDayUT = julianDay(date)
        var dayFraction = (julianDayUT + 0.5).truncatingRemainder(dividingBy: 1.0)
        if dayFraction < 0 { dayFraction += 1.0 }
        let utMinutes = dayFraction * 1_440.0

        // True solar time (minutes) = mean time + EoT + 4 min per degree of east
        // longitude; hour angle is 4 min of time per degree, centred on noon.
        let trueSolarTimeMinutes = utMinutes + equationOfTimeMinutes + 4.0 * longitudeDeg
        return wrap180(trueSolarTimeMinutes / 4.0 - 180.0)
    }

    private static func elevationDegrees(
        declinationDeg: Double,
        latitudeDeg: Double,
        hourAngleRad: Double
    ) -> Double {
        let declinationRad = declinationDeg.radians
        let latitudeRad = latitudeDeg.radians
        // sin h = sinφ·sinδ + cosφ·cosδ·cosH (Meeus 13.6).
        let sinAltitude =
            sin(latitudeRad) * sin(declinationRad)
            + cos(latitudeRad) * cos(declinationRad) * cos(hourAngleRad)
        // Clamp so asin never sees a value nudged past ±1 by rounding: keeps
        // the poles (|sin h| → 1) finite rather than NaN.
        let clampedSinAltitude = min(1.0, max(-1.0, sinAltitude))
        return asin(clampedSinAltitude).degrees
    }

    private static func azimuthDegrees(
        declinationDeg: Double,
        latitudeDeg: Double,
        hourAngleRad: Double
    ) -> Double {
        let declinationRad = declinationDeg.radians
        let latitudeRad = latitudeDeg.radians
        // Meeus 13.5 gives the azimuth measured from the SOUTH, positive to the
        // west: A = atan2(sinH, cosH·sinφ − tanδ·cosφ). We fold cosδ through to
        // avoid tanδ, then add 180° to reference it to the north.
        let southAzimuthRad = atan2(
            sin(hourAngleRad) * cos(declinationRad),
            cos(hourAngleRad) * sin(latitudeRad) * cos(declinationRad)
                - sin(declinationRad) * cos(latitudeRad)
        )
        return normalizeDegrees(southAzimuthRad.degrees + 180.0)
    }
}

// MARK: - Angle utilities

extension Double {
    /// Interpret this value as an angle in degrees and return it in radians.
    fileprivate var radians: Double { self * .pi / 180.0 }

    /// Interpret this value as an angle in radians and return it in degrees.
    fileprivate var degrees: Double { self * 180.0 / .pi }
}

/// Wrap an angle in degrees into `0..<360`.
private func normalizeDegrees(_ value: Double) -> Double {
    let remainder = value.truncatingRemainder(dividingBy: 360.0)
    return remainder < 0 ? remainder + 360.0 : remainder
}

/// Wrap an angle in degrees into `-180...180`.
private func wrap180(_ value: Double) -> Double {
    let normalized = normalizeDegrees(value)
    return normalized > 180.0 ? normalized - 360.0 : normalized
}
