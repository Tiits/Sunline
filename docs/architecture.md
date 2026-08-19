# Architecture

> Stub — expand as the domain logic is implemented.

## Overview

Sunline is split into a UI-free domain package and a thin SwiftUI app that
depends on it.

```
┌─────────────────────────────┐
│  Sunline (app target)       │   SwiftUI views, view models, app lifecycle
│  — no astronomy / geodesy    │
└──────────────┬──────────────┘
               │ depends on
               ▼
┌─────────────────────────────┐
│  SunlineCore (Swift package) │   pure Swift + Foundation, no UI
│  Solar · Geo · FlightPlan    │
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
The route model and its parsing.

- `Waypoint` — position, ETA, and flight level, with `altitudeInMeters`.
- `FlightPlan` — an ordered list of waypoints.
- `FlightPlanParser` (protocol) + `TextFlightPlanParser` — parse a route
  description into a `FlightPlan`. *(parsing: TODO)*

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
