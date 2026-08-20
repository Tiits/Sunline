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
Solar position and the altitude-corrected horizon.

- `SunPosition` — altitude/azimuth value type.
- `SolarEvent` / `SolarEventKind` — a sunrise or sunset with its time, position,
  and bearing relative to the aircraft track.
- `SolarPositionCalculator` (protocol) + `AstronomicalSolarCalculator` — Sun
  position and horizon dip. *(calculations: TODO)*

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

Dead reckoning (resolving a coordinate-less fix from the preceding point) and OFP
import are separate, later modules; the schema and gap bound already anticipate
them.

**Source precision (record, don't fix).** OFP coordinates are printed to 0.1
arcminute (~90 m), so on legs of a few nautical miles the *derived track* carries
several degrees of quantisation error — e.g. the ~10° descent turn at TOD is real
but trustworthy only to ≈ ±3°. TTM is printed to 1 minute, so *derived ground
speed* is meaningless on short legs (and the whole-nm leg distances are why the
occasional near-straight gap has `L < D` and clamps). None of this needs fixing,
but a later feature must not present these derived numbers to a false precision.

## Planned computation flow

Once implemented, the end-to-end flow is expected to be:

1. Parse a flight plan into `[Waypoint]` (`FlightPlanParser`).
2. Interpolate aircraft position and altitude over time along each leg
   (`Geodesy`).
3. Sample the Sun's altitude against the altitude-corrected horizon to detect
   sunrise/sunset crossings (`SolarPositionCalculator`).
4. Emit `SolarEvent`s with time, position, and Sun bearing relative to track.

## Open questions

- Exact solar-position algorithm (e.g. NOAA vs. Meeus) and required accuracy.
- Flight-plan text format(s) to support.
- Time-sampling resolution vs. root-finding for event times.
