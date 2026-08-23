import Foundation
import Testing

@testable import SunlineCore

/// Validation of `SolarEventFinder` — the module that composes Solar, Geo and
/// FlightPlan into sunrise/sunset events with an honest uncertainty budget.
///
/// Two validation tracks, following the CLAUDE.md discipline (measure first, bound
/// just above the floor, name the mechanism):
///
/// - the **real LX19 fixture**, reported in full so the numbers are visible; and
/// - **synthetic** plans for the cases the fixture cannot cover, several driven by
///   an injected fake Sun (a controllable elevation function) so crossing detection
///   and bisection are exercised independently of the real astronomy.
@Suite("SolarEventFinder")
struct SolarEventFinderTests {
    private static let geodesy = SphericalGeodesy()

    // MARK: - Fake Sun

    /// A `SolarPositionCalculator` whose elevation and azimuth are supplied as
    /// closures — the controllable Sun the `SolarPositionCalculator` protocol was
    /// kept for. Elevation is usually written as a function of time alone.
    private struct ClosureSolarCalculator: SolarPositionCalculator {
        let elevation: @Sendable (Coordinate, Date) -> Double
        let azimuth: @Sendable (Coordinate, Date) -> Double

        init(
            azimuth: @escaping @Sendable (Coordinate, Date) -> Double = { _, _ in 90 },
            elevation: @escaping @Sendable (Coordinate, Date) -> Double
        ) {
            self.elevation = elevation
            self.azimuth = azimuth
        }

        func geometricPosition(at coordinate: Coordinate, date: Date) -> SunPosition {
            SunPosition(
                altitude: elevation(coordinate, date), azimuth: azimuth(coordinate, date))
        }
    }

    // MARK: - Date helpers

    private static func utc(_ string: String) -> Date {
        let fields = string.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        precondition(fields.count == 6, "bad UTC string \(string)")
        var components = DateComponents()
        components.year = fields[0]
        components.month = fields[1]
        components.day = fields[2]
        components.hour = fields[3]
        components.minute = fields[4]
        components.second = fields[5]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: components)!
    }

    // MARK: - LX19 fixture loader (airborne rows, faithful to FlightPlanTests)

    private struct Fixture: Decodable {
        struct Row: Decodable {
            let ident: String
            let legDistanceNm: Double?
            let flightLevel: String
            let fieldElevationFt: Double?
            let ttmRaw: String?
            let elapsedMinutes: Double?
            let latitude: Double?
            let longitude: Double?
        }
        let waypoints: [Row]
    }

    private static let fixture: Fixture = {
        let url =
            Bundle.module.url(
                forResource: "lx19_ewr_zrh", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "lx19_ewr_zrh", withExtension: "json")!
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(Fixture.self, from: try! Data(contentsOf: url))
    }()

    /// Takeoff (brake release, elapsed 0): off-block 01:45Z + taxi-out 00:19.
    private static let lx19Takeoff = utc("2026-08-18T02:04:00Z")

    private static func lx19Plan() throws -> FlightPlan {
        let waypoints = fixture.waypoints.compactMap { row -> Waypoint? in
            guard row.ttmRaw != nil, let minutes = row.elapsedMinutes else { return nil }
            let vertical: VerticalState
            switch row.flightLevel {
            case "GND":
                vertical = .ground(
                    elevationInMeters: (row.fieldElevationFt ?? 0) * VerticalState.metersPerFoot)
            case "CLB": vertical = .climbing
            case "DSC": vertical = .descending
            default: vertical = .level(Int(row.flightLevel.dropFirst(2))!)
            }
            let coordinate =
                (row.latitude != nil && row.longitude != nil)
                ? Coordinate(latitude: row.latitude!, longitude: row.longitude!) : nil
            return Waypoint(
                identifier: row.ident, coordinate: coordinate, elapsed: minutes * 60.0,
                vertical: vertical,
                legDistanceInMeters: row.legDistanceNm.map {
                    $0 * UnresolvedGap.metersPerNauticalMile
                }
            )
        }
        return try FlightPlan(name: "LX19", anchor: lx19Takeoff, waypoints: waypoints)
    }

    // MARK: - Reporting helper

    /// The full LX19 report as the shared `SolarEventReport.formattedText` renders it.
    ///
    /// This is the walking-skeleton acceptance string: the app displays exactly this,
    /// through the same formatter, so a mismatch here means the *app* would mismatch
    /// too (a resource-loading, anchoring, or time-zone bug — the thing the checkpoint
    /// exists to catch). Byte-for-byte.
    private static let expectedLX19Report =
        "SUNRISE 06:10:54Z ±29 s, 51.84N 25.19W, FL270, sun az 63.6, track 76.3, "
        + "relative 347.3, dh/dt 4.84e-03 deg/s, disc-crossing 109 s, "
        + "depression ±0.1248, floor 0.0160, gap 0.0000, total 0.1408"

    private static func iso(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%02d:%02d:%02dZ", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    // MARK: - LX19: report every event, with the full breakdown

    @Test("LX19: the transatlantic dawn is found, with a full uncertainty breakdown")
    func lx19Report() throws {
        let plan = try Self.lx19Plan()
        let finder = SolarEventFinder()
        let report = finder.report(for: plan)

        // Render through the one shared formatter — the exact string the app shows.
        let rendered = report.formattedText
        print("[SolarEventFinder] LX19 KEWR→LSZH, takeoff \(Self.iso(Self.lx19Takeoff)) 2026-08-18")
        print("  window \(Self.iso(plan.startTime)) … \(Self.iso(plan.endTime))")
        print("  events: \(report.events.count)   near-misses: \(report.nearMisses.count)")
        print(rendered)

        // The acceptance check: byte-for-byte the string the app renders on launch.
        #expect(rendered == Self.expectedLX19Report)

        // Eastbound overnight into an August dawn: exactly one sunrise, no sunset.
        #expect(report.events.count == 1)
        let sunrise = try #require(report.events.first)
        #expect(sunrise.kind == .sunrise)
        // Its time lies inside the flight window.
        let time = try #require(sunrise.time)
        #expect(time >= plan.startTime && time <= plan.endTime)
        // Mid-latitude, cruising: reliable, and the depression disagreement dominates.
        #expect(sunrise.isReliable)
        #expect(sunrise.uncertainty.dominantSource == .depressionModel)
    }

    // MARK: - Fake Sun: linear ramp crossing detection and bisection

    /// A level 2-hour plan at constant FL, so the horizon threshold is constant and
    /// a linear elevation ramp has an analytic crossing time.
    private func levelRampPlan(anchor: Date, flightLevel: Int) throws -> FlightPlan {
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 45, longitude: -30),
                elapsed: 0, vertical: .level(flightLevel)),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 45, longitude: -20),
                elapsed: 7200, vertical: .level(flightLevel)),
        ]
        return try FlightPlan(anchor: anchor, waypoints: waypoints)
    }

    /// The constant horizon threshold for a level plan at `flightLevel`, at `date`.
    /// Mirrors the finder: the depression already carries the horizontal refraction,
    /// so only the semi-diameter is added here.
    private func threshold(flightLevel: Int, date: Date) -> Double {
        let altitude =
            Double(flightLevel) * VerticalState.feetPerFlightLevel * VerticalState.metersPerFoot
        let depGeo = GeometricHorizonDepression().depressionDegrees(altitudeInMeters: altitude)
        let depRefr = RefractedHorizonDepression().depressionDegrees(altitudeInMeters: altitude)
        let nominalDepression = (depGeo + depRefr) / 2
        return -(nominalDepression + SolarEphemeris.semiDiameter(on: date))
    }

    @Test("Fake Sun: an upward ramp is a sunrise, bisected to the analytic time")
    func rampSunriseBisection() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)

        // Elevation rises 4°/hour through the threshold, crossing at t = 3600 s.
        let slope = 4.0 / 3600.0
        let crossElapsed = 3600.0
        let base = thr - slope * crossElapsed
        let calc = ClosureSolarCalculator { _, date in
            base + slope * date.timeIntervalSince(anchor)
        }
        let finder = SolarEventFinder(calculator: calc)
        let events = finder.solarEvents(for: plan)

        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.kind == .sunrise)
        let time = try #require(event.time)
        let error = abs(time.timeIntervalSince(anchor) - crossElapsed)
        print(
            "[SolarEventFinder] ramp sunrise: bisection error = \(String(format: "%.2e", error)) s")
        // Bisection floor: 60 halvings of a 30 s bracket is far below 1 ms.
        #expect(error < 1e-2)
        // Rate ≈ slope; disc crossing ≈ diameter/slope.
        #expect(abs(event.uncertainty.crossingRateDegreesPerSecond - slope) < slope * 0.05)
        #expect(event.isReliable)
    }

    @Test("Fake Sun: a downward ramp is a sunset")
    func rampSunset() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)
        let slope = -4.0 / 3600.0
        let base = thr - slope * 3600.0
        let calc = ClosureSolarCalculator { _, date in base + slope * date.timeIntervalSince(anchor)
        }
        let events = SolarEventFinder(calculator: calc).solarEvents(for: plan)
        #expect(events.count == 1)
        #expect(events.first?.kind == .sunset)
    }

    @Test("Fake Sun: multiple crossings on one flight alternate rise/set")
    func multipleCrossings() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)
        // A cosine about the threshold, 80-minute period over the 2-hour window,
        // starting above the horizon: three interior crossings (set, rise, set), with
        // the endpoints clear of the threshold so nothing is ambiguous.
        let amplitude = 3.0
        let period = 4800.0
        let calc = ClosureSolarCalculator { _, date in
            thr + amplitude * cos(2 * .pi * date.timeIntervalSince(anchor) / period)
        }
        let events = SolarEventFinder(calculator: calc).solarEvents(for: plan)
        print("[SolarEventFinder] cosine crossings: \(events.map { $0.kind.rawValue })")
        #expect(events.count == 3)
        #expect(events.map(\.kind) == [.sunset, .sunrise, .sunset])
    }

    @Test("Event ids are deterministic across recompute and distinct within a report")
    func deterministicEventIDs() throws {
        // Determinism: the same flight scanned twice yields identical ids. This is the
        // property that keeps a saved FlightObservation bound to its event across a
        // reload, which recomputes the report from the persisted plan.
        let plan = try Self.lx19Plan()
        let first = SolarEventFinder().report(for: plan)
        let second = SolarEventFinder().report(for: plan)
        #expect(first.events.map(\.id) == second.events.map(\.id))
        #expect(first.nearMisses.map(\.id) == second.nearMisses.map(\.id))

        // Byte-identical once encoded: no per-run state survives into the record.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(first) == encoder.encode(second))

        // Uniqueness: a multi-crossing flight must give every crossing a distinct id,
        // or observations against different crossings would collide. The three-crossing
        // synthetic cosine is the stress case.
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let ramp = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)
        let cosine = ClosureSolarCalculator { _, date in
            thr + 3.0 * cos(2 * .pi * date.timeIntervalSince(anchor) / 4800.0)
        }
        let multi = SolarEventFinder(calculator: cosine).report(for: ramp)
        #expect(multi.events.count == 3)
        #expect(Set(multi.events.map(\.id)).count == multi.events.count)
    }

    // MARK: - Profile ↔ events correspondence

    /// The strict sign changes of a report's sampled profile, as `(bracket, kind)` —
    /// exactly the zeros the finder detects as crossings. A pair rising through zero
    /// is a sunrise, falling through is a sunset, mirroring the finder.
    private static func profileSignChanges(_ report: SolarEventReport)
        -> [(low: Date, high: Date, kind: SolarEventKind)]
    {
        let profile = report.profile
        guard profile.count >= 2 else { return [] }
        var changes: [(low: Date, high: Date, kind: SolarEventKind)] = []
        for index in 0..<(profile.count - 1) {
            let low = profile[index]
            let high = profile[index + 1]
            let a = low.elevationMinusThresholdDegrees
            let b = high.elevationMinusThresholdDegrees
            guard a * b < 0 else { continue }
            changes.append((low.time, high.time, a < b ? .sunrise : .sunset))
        }
        return changes
    }

    /// The profile and the events come from the same scan, so their zeros must agree
    /// one-to-one, in order and in kind, and every determined event must sit inside
    /// its own sign-change bracket. Any disagreement is a bug.
    private func expectProfileMatchesEvents(
        _ report: SolarEventReport, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let changes = Self.profileSignChanges(report)
        #expect(changes.count == report.events.count, sourceLocation: sourceLocation)
        #expect(
            changes.map(\.kind) == report.events.map(\.kind), sourceLocation: sourceLocation)
        for (change, event) in zip(changes, report.events) {
            guard let time = event.time else { continue }
            #expect(
                time >= change.low && time <= change.high, sourceLocation: sourceLocation)
        }
    }

    @Test("Profile sign changes correspond exactly to the events found")
    func profileMatchesEvents() throws {
        // Real astronomy, single crossing: the LX19 dawn.
        expectProfileMatchesEvents(SolarEventFinder().report(for: try Self.lx19Plan()))

        // Fake Sun, three alternating crossings: a cosine straddling the threshold.
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)
        let cosine = ClosureSolarCalculator { _, date in
            thr + 3.0 * cos(2 * .pi * date.timeIntervalSince(anchor) / 4800.0)
        }
        let cosineReport = SolarEventFinder(calculator: cosine).report(for: plan)
        #expect(cosineReport.events.count == 3)
        expectProfileMatchesEvents(cosineReport)

        // No crossings: polar night has no events and therefore no sign changes.
        let polarAnchor = Self.utc("2026-12-21T00:00:00Z")
        let polar = try FlightPlan(
            anchor: polarAnchor,
            waypoints: [
                Waypoint(
                    identifier: "P0", coordinate: Coordinate(latitude: 85, longitude: 0),
                    elapsed: 0, vertical: .level(350)),
                Waypoint(
                    identifier: "P1", coordinate: Coordinate(latitude: 85, longitude: 30),
                    elapsed: 12 * 3600, vertical: .level(350)),
            ])
        let polarReport = SolarEventFinder().report(for: polar)
        #expect(polarReport.events.isEmpty)
        #expect(Self.profileSignChanges(polarReport).isEmpty)
        // The profile is still populated — the whole window was sampled.
        #expect(!polarReport.profile.isEmpty)
    }

    // MARK: - Fake Sun: grazing and near-miss

    @Test("Fake Sun: a shallow near-miss is reported, not an event")
    func shallowNearMiss() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)
        // A parabola whose minimum sits 0.03° ABOVE the threshold — the Sun dips
        // toward the horizon and climbs back without crossing. Curvature small so the
        // extremum is wide and unmissable.
        let apex = 3600.0
        let gMin = 0.03
        let k = 2.0e-8  // °/s²
        let calc = ClosureSolarCalculator { _, date in
            let dt = date.timeIntervalSince(anchor) - apex
            return thr + gMin + 0.5 * k * dt * dt
        }
        let report = SolarEventFinder(calculator: calc).report(for: plan)
        print(
            "[SolarEventFinder] near-miss: events=\(report.events.count) nearMisses=\(report.nearMisses.count) closest=\(report.nearMisses.first.map { String(format: "%+.4f", $0.closestApproachDegrees) } ?? "—")°"
        )
        #expect(report.events.isEmpty)
        #expect(report.nearMisses.count == 1)
        let nearMiss = try #require(report.nearMisses.first)
        // Stayed above the threshold (day): positive closest approach ≈ +0.03°.
        #expect(nearMiss.closestApproachDegrees > 0)
        #expect(abs(nearMiss.closestApproachDegrees - gMin) < 0.01)
    }

    @Test("Fake Sun: a grazing crossing explodes the uncertainty rather than lying")
    func grazingCrossingUncertaintyExplodes() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        let plan = try levelRampPlan(anchor: anchor, flightLevel: 350)
        let thr = threshold(flightLevel: 350, date: anchor)

        // A very slow ramp: 0.02°/hour through the threshold. dh/dt is ~200× shallower
        // than the 4°/hour case, so the same elevation error maps to a vastly larger
        // time error.
        let slope = 0.02 / 3600.0
        let base = thr - slope * 3600.0
        let calc = ClosureSolarCalculator { _, date in base + slope * date.timeIntervalSince(anchor)
        }
        let event = try #require(SolarEventFinder(calculator: calc).solarEvents(for: plan).first)

        print(
            "[SolarEventFinder] grazing crossing: dh/dt=\(String(format: "%.2e", event.uncertainty.crossingRateDegreesPerSecond))°/s worstCase=\(event.worstCaseSeconds.map { String(format: "%.0f", $0) } ?? "nil") disc=\(String(format: "%.0f", event.discCrossingSeconds))s reliable=\(event.isReliable) cause=\(event.reliabilityCause?.rawValue ?? "—")"
        )
        // The disc takes far longer than an hour to clear → time is indeterminable.
        #expect(event.time == nil)
        #expect(event.worstCaseSeconds == nil)
        #expect(!event.isReliable)
        #expect(event.reliabilityCause == .grazingGeometry)
        // But the event is still fully reported: kind, position, disc duration, rate.
        #expect(event.discCrossingSeconds > 3600)
    }

    // MARK: - Fake Sun: an event inside an unresolved gap

    @Test("Fake Sun: an event inside an unresolved gap inherits the gap uncertainty")
    func eventInsideUnresolvedGap() throws {
        let anchor = Date(timeIntervalSinceReferenceDate: 0)
        // Two resolved endpoints ~212 nm of direct distance apart (5° of longitude at
        // 45°N), with an unresolved middle whose summed leg distances are 260 nm — a
        // real routed detour, so the gap is consistent (L > D) and its bound is
        // non-trivial (~1.25°). The crossing is arranged to fall inside it.
        let nm = UnresolvedGap.metersPerNauticalMile
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 45, longitude: -40),
                elapsed: 0, vertical: .level(350)),
            Waypoint(
                identifier: "M", coordinate: nil, elapsed: 3600, vertical: .level(350),
                legDistanceInMeters: 130 * nm),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 45, longitude: -35),
                elapsed: 7200, vertical: .level(350), legDistanceInMeters: 130 * nm),
        ]
        let plan = try FlightPlan(anchor: anchor, waypoints: waypoints)
        let gap = try #require(plan.unresolvedGaps().first)

        let thr = threshold(flightLevel: 350, date: anchor)
        // Cross at t = 3000 s, inside the A→B gap (which spans the whole 0…7200 leg).
        let slope = 4.0 / 3600.0
        let base = thr - slope * 3000.0
        let calc = ClosureSolarCalculator { _, date in base + slope * date.timeIntervalSince(anchor)
        }
        let event = try #require(SolarEventFinder(calculator: calc).solarEvents(for: plan).first)

        let expectedGapDegrees = gap.maxDeviationInNauticalMiles / 60.0
        print(
            "[SolarEventFinder] gap event: id=\(event.unresolvedGapID ?? "—") gap term=\(String(format: "%.4f", event.uncertainty.positionGapDegrees))° (expected \(String(format: "%.4f", expectedGapDegrees))°) dominant=\(event.uncertainty.dominantSource.rawValue)"
        )
        #expect(event.unresolvedGapID == gap.id)
        #expect(event.uncertainty.positionGapDegrees > 0)
        #expect(abs(event.uncertainty.positionGapDegrees - expectedGapDegrees) < 1e-9)
        // The gap term is the largest here, and it lifts the total above the dip band.
        #expect(event.uncertainty.dominantSource == .positionGap)
        #expect(
            event.uncertainty.totalElevationDegrees
                > event.uncertainty.depressionModelHalfWidthDegrees
                + event.uncertainty.solarFloorDegrees)
    }

    // MARK: - Real astronomy: polar day and polar night (zero events, no NaN)

    @Test("Real astronomy: polar day yields no events and no NaN")
    func polarDay() throws {
        // 85°N at the June solstice: the Sun circles well above the horizon all day.
        let anchor = Self.utc("2026-06-21T00:00:00Z")
        let waypoints = [
            Waypoint(
                identifier: "P0", coordinate: Coordinate(latitude: 85, longitude: 0),
                elapsed: 0, vertical: .level(350)),
            Waypoint(
                identifier: "P1", coordinate: Coordinate(latitude: 85, longitude: 30),
                elapsed: 12 * 3600, vertical: .level(350)),
        ]
        let plan = try FlightPlan(anchor: anchor, waypoints: waypoints)
        let report = SolarEventFinder().report(for: plan)
        print(
            "[SolarEventFinder] polar day: events=\(report.events.count) nearMisses=\(report.nearMisses.count)"
        )
        #expect(report.events.isEmpty)
        #expect(report.nearMisses.isEmpty)
    }

    @Test("Real astronomy: polar night yields no events and no NaN")
    func polarNight() throws {
        // 85°N at the December solstice: the Sun stays far below the horizon.
        let anchor = Self.utc("2026-12-21T00:00:00Z")
        let waypoints = [
            Waypoint(
                identifier: "P0", coordinate: Coordinate(latitude: 85, longitude: 0),
                elapsed: 0, vertical: .level(350)),
            Waypoint(
                identifier: "P1", coordinate: Coordinate(latitude: 85, longitude: 30),
                elapsed: 12 * 3600, vertical: .level(350)),
        ]
        let plan = try FlightPlan(anchor: anchor, waypoints: waypoints)
        let report = SolarEventFinder().report(for: plan)
        print(
            "[SolarEventFinder] polar night: events=\(report.events.count) nearMisses=\(report.nearMisses.count)"
        )
        #expect(report.events.isEmpty)
        #expect(report.nearMisses.isEmpty)
    }

    // MARK: - Real astronomy: high-latitude grazing tangency

    @Test("Real astronomy: a high-latitude grazing crossing has huge, honest uncertainty")
    func highLatitudeGrazing() throws {
        // Near 62°N around local midnight at the solstice, the Sun's lower culmination
        // (declination + latitude − 90 ≈ −4.6°) dips just below the FL350 horizon
        // threshold (≈ −4.05°): a shallow tangential crossing where dh/dt is tiny. The
        // window straddles 00:00 UTC (solar midnight near longitude 0).
        let anchor = Self.utc("2026-06-21T21:00:00Z")
        let waypoints = [
            Waypoint(
                identifier: "G0", coordinate: Coordinate(latitude: 62, longitude: 0),
                elapsed: 0, vertical: .level(350)),
            Waypoint(
                identifier: "G1", coordinate: Coordinate(latitude: 62, longitude: 2),
                elapsed: 6 * 3600, vertical: .level(350)),
        ]
        let plan = try FlightPlan(anchor: anchor, waypoints: waypoints)
        let report = SolarEventFinder().report(for: plan)
        print(
            "[SolarEventFinder] high-lat grazing: events=\(report.events.count) nearMisses=\(report.nearMisses.count)"
        )
        for event in report.events { print("    " + event.formattedLine) }
        // The Sun dips just below the threshold and climbs back: a sunset then a
        // sunrise, both grazing.
        #expect(report.events.count == 2)
        #expect(report.events.map(\.kind) == [.sunset, .sunrise])
        for event in report.events {
            // Never a confident time: the shallow rate is what blows the bound, so the
            // cause is the geometry, not any elevation term.
            #expect(!event.isReliable)
            #expect(event.reliabilityCause == .grazingGeometry)
            // Order-of-magnitude larger than the mid-latitude case. Measured ≈ 379 s
            // here versus 29 s for the LX19 dawn — a >10× explosion, well past the
            // 300 s reliability threshold. Bounded just below the measured floor.
            if let worst = event.worstCaseSeconds {
                #expect(worst > 300)
            }
        }
    }

    // MARK: - Real astronomy: westbound outrunning the terminator

    @Test("Real astronomy: a fast westbound evening flight outruns sunset")
    func westboundOutrunsTerminator() throws {
        // Evening at 60°N: the Sun sits on the horizon at 18:00Z (hour angle 90° at the
        // equinox). The terminator sweeps west at 15°/hour of longitude; flying west at
        // 20°/hour (100° in 5 hours) keeps ahead of it, so the hour angle shrinks and
        // the Sun climbs rather than sets.
        let anchor = Self.utc("2026-03-20T18:00:00Z")
        let waypoints = [
            Waypoint(
                identifier: "W0", coordinate: Coordinate(latitude: 60, longitude: 0),
                elapsed: 0, vertical: .level(350)),
            Waypoint(
                identifier: "W1", coordinate: Coordinate(latitude: 60, longitude: -100),
                elapsed: 5 * 3600, vertical: .level(350)),
        ]
        let plan = try FlightPlan(anchor: anchor, waypoints: waypoints)
        let events = SolarEventFinder().solarEvents(for: plan)
        print("[SolarEventFinder] westbound: events=\(events.map { $0.kind.rawValue })")
        // No sunset — the flight keeps pace with the terminator.
        #expect(!events.contains { $0.kind == .sunset })
    }
}
