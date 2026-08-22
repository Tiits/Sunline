# Architecture

> Stub — expand as the domain logic is implemented.

## Overview

Sunline is split into a UI-free domain package and a thin SwiftUI app that
depends on it.

```
┌─────────────────────────────┐
│  Sunline (app target)       │   SwiftUI views, view models, app lifecycle
│  — no astronomy / geodesy   │
└──────────────┬──────────────┘
               │ depends on
               ▼
┌─────────────────────────────┐
│  SunlineCore (Swift package)│   pure Swift + Foundation, no UI
│  Solar · Geo · FlightPlan   │
└─────────────────────────────┘
```

The dependency points one way only: the app imports `SunlineCore`; the package
never imports the app or any UI framework. See [../CLAUDE.md](../CLAUDE.md) for
the boundary rule.

## SunlineCore modules

### `Geo/`
Geographic primitives and great-circle geometry.

- `Coordinate` — latitude/longitude value type.
- `Geodesy` (protocol) + `SphericalGeodesy` — initial bearing, along-arc track,
  distance, and interpolation along a great-circle path, on a spherical Earth
  (a 3D unit-vector / slerp formulation; measured to sit within ~56 m of the
  WGS84 geodesic over realistic 100–500 nm legs — see the type's doc comment).
  - **Zero-length legs are FlightPlan's responsibility.** For coincident
    endpoints the great circle is undefined, so `initialBearing`/`track` return
    0° by contract (finite, never NaN). A duplicated waypoint would therefore
    read as a silent due-north track, so `FlightPlan` must collapse or reject
    zero-length segments rather than rely on this degenerate contract.

### `Solar/`
Solar position, the altitude-corrected horizon, and event finding.

- `SunPosition` — altitude/azimuth value type.
- `SolarEphemeris` — the compact Meeus/NOAA solar series (position, refraction,
  semi-diameter, angular diameter). Geocentric and airless; observer geometry is
  the caller's.
- `SolarPositionCalculator` (protocol) + `AstronomicalSolarCalculator` — Sun
  position, kept a protocol so event finding runs against a controllable fake Sun.
- `HorizonDepressionModel` (protocol) + `GeometricHorizonDepression` /
  `RefractedHorizonDepression` — the two standard models of the full depression of
  the horizon threshold below the astronomical horizon: horizon dip **plus**
  horizontal refraction, as one quantity. That sum is the one genuinely uncertain
  term in the threshold and cannot be settled from first principles for a ray
  grazing from cruise; it is modelled as a sum because no observation can separate
  dip from refraction. Both live behind the protocol and the finder bounds its
  answer by their disagreement (~0.30° at FL390). A calibrated empirical model can
  be added later with no change to the interface — the one scalar it needs is
  `altitude → depression`.
- `SolarEvent` / `SolarEventKind` — a sunrise or sunset. Reported as an **interval,
  not a point**: `EventTiming` carries the best-estimate time and its ± bound, or
  marks the time `.indeterminable` when the disc lingers on the horizon over an
  hour. Carries position, altitude, solar azimuth, bearing relative to track, the
  `EventUncertainty` budget, an `isReliable` flag with a `ReliabilityCause`, the
  disc-crossing duration, and the `UnresolvedGap` id if the event falls in one.
- `EventUncertainty` — the honesty model. Every source is an **elevation** error
  (dip-model disagreement, the solar-position floor, unresolved-gap position),
  summed *linearly* because they are bounds not standard deviations, then divided
  **once** by `dh/dt` — the numerical, path-inclusive crossing rate — to reach the
  worst-case seconds. Grazing tangency is that shared divisor, not a separate term.
- `SolarNearMiss` — a grazing approach that did not cross but came within the
  combined elevation uncertainty; reported separately so it is never mistaken for
  an event.
- `SolarEventFinder` (`report(for:)` / `solarEvents(for:)` / `nearMisses(for:)`) —
  samples `elevation − threshold` along the flight (30 s grid), detects sign
  changes and grazing minima, and refines each by bisection. Zero events (polar
  day/night, a westbound flight outrunning the terminator) and multiple events on
  one flight are both normal; it assumes neither one sunrise nor one sunset.

### `FlightPlan/`
The route model.

- `Waypoint` — an identifier, an **optional** WGS84 coordinate, a **cumulative
  elapsed** time from the plan anchor, and a `VerticalState`. Carries per-field
  `WaypointProvenance` (imported / user-entered / derived) and the
  `legDistanceInMeters` / `inboundTrackDegrees` dead-reckoning hints. Identity is
  the identifier disambiguated by a positional `occurrence` (`TOC`, `TOC#1`).
- `VerticalState` — `.ground(elevationInMeters:)` / `.level(Int)` / `.climbing` /
  `.descending`; `.climbing`/`.descending` carry no altitude (interpolated
  through). Models the OFP's `GND`/`FLxxx`/`CLB`/`DSC` honestly.
- `FlightPlan` — waypoints plus one absolute `anchor`. Absolute time is
  `anchor + elapsed`, so `reAnchored(to:)` is O(1). `state(at:) -> FlightState?`
  interpolates position (great circle between flanking *resolved* waypoints),
  altitude (linear in time between flanking *known-level* waypoints), and track,
  returning `nil` outside `[startTime, endTime]`. Edits go through the validating
  `init` (see `replacingWaypoint(id:with:)`); construction rejects non-monotonic
  times, unresolved terminals, and zero-length legs (`FlightPlanError`).
- `FlightState` — the interpolated coordinate, altitude, true track and time,
  plus the id of the `UnresolvedGap` it falls in (if any).
- `UnresolvedGap` — the position-error bound `√(L²−D²)/2` for a leg interpolated
  across coordinate-less waypoints (`L` = summed leg distances, `D` = direct
  distance); clamped to 0 and flagged when `L < D`. Derived from the current
  waypoints (`FlightPlan.unresolvedGaps()`), the single source of truth.
- `FlightPlanParser` (protocol) + `TextFlightPlanParser` — parse a route
  description into a `FlightPlan`. *(parsing: TODO)*

Dead reckoning (resolving a coordinate-less fix from the preceding point) is a
separate, later module (Part 2b); the schema and gap bound already anticipate it.

### `OFP/`
Importing an airline Operational Flight Plan. The extraction half is in the
`SunlineImport` package (PDFKit → positioned text); everything below is pure Swift
in `SunlineCore`.

- **Part 1 — extraction.** `OFPParser` transcribes the positioned text into an
  `OFPRawDocument` (faithful `OFPRawWaypointRow`s, header, verbatim Route Summary
  and ATC blocks). `OFPFieldScalars` isolates the trap-prone conversions (`H.MM`
  timing, `DDMM.M` coordinates, the parenthesised true track, the `CLB`/`DSC` FL
  states). It invents nothing: designators stay abbreviated, terminals unresolved,
  ground rows un-reclassified.
- **Part 2a — reconciliation.** `OFPReconciler` turns that into a resolved
  `OFPReconciledDocument`: `OceanicDesignator` decodes the oceanic points (matched
  against the Route Summary and triple-guarded by count, digit agreement, and leg
  distance); the terminals are resolved (departure from the header, arrival via an
  `AirportResolver` — `BundledAirportTable` over the committed OurAirports table);
  and the ground rows are reclassified to `GND`. `OFPFlightPlanBuilder` maps the
  result onto a `FlightPlan`, dropping the untimed gate stubs and carrying
  `.imported`/`.derived` provenance. No dead reckoning — unresolved fixes stay
  unresolved and the plan keeps its `UnresolvedGap`s.

**Source precision (record, don't fix).** OFP coordinates are printed to 0.1
arcminute (~90 m), so on legs of a few nautical miles the *derived track* carries
several degrees of quantisation error — e.g. the ~10° descent turn at TOD is real
but trustworthy only to ≈ ±3°. TTM is printed to 1 minute, so *derived ground
speed* is meaningless on short legs (and the whole-nm leg distances are why the
occasional near-straight gap has `L < D` and clamps). None of this needs fixing,
but a later feature must not present these derived numbers to a false precision.

## Computation flow

The end-to-end flow, with only parsing still to come:

1. Parse a flight plan into `[Waypoint]` (`FlightPlanParser`). *(TODO)*
2. Interpolate aircraft position and altitude over time along each leg
   (`FlightPlan.state(at:)` over `Geodesy`).
3. Sample the Sun's altitude against the altitude-corrected horizon to detect
   sunrise/sunset crossings and grazing near-misses, and refine by bisection
   (`SolarEventFinder` over `SolarPositionCalculator` + `HorizonDepressionModel`).
4. Emit `SolarEvent`s — a bounded time interval, position, Sun bearing relative to
   track, and a separable uncertainty budget — plus any `SolarNearMiss`es.

## Open questions

- Flight-plan text format(s) to support.
- A calibrated empirical `HorizonDepressionModel`, fitted against real flight-deck
  observations, to tighten the depression interval.
