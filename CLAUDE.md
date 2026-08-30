# CLAUDE.md

Guidance for working in this repository.

## What Sunline is

An iOS/iPadOS SwiftUI app that computes sunrise/sunset timing, position, and
Sun-relative bearing along a flight plan, corrected for the horizon dip at
cruise altitude. See [README.md](README.md) and
[docs/architecture.md](docs/architecture.md).

## Architecture

Two layers with a strict, one-directional boundary:

- **`Packages/SunlineCore`** — all domain logic: solar position (`Solar/`),
  geodesy (`Geo/`), and flight-plan models and parsing (`FlightPlan/`). Pure
  Swift + Foundation.
- **App target (`Sunline/`)** — SwiftUI views, view models, app lifecycle.
  Depends on `SunlineCore`.

### The boundary rule (do not cross)

- `SunlineCore` **must not** import SwiftUI, UIKit, or any UI framework, and
  must stay runnable under `swift test` with no simulator.
- The app target **must not** contain astronomy or geodesy code. Any such logic
  belongs in `SunlineCore`. The app consumes the core's value types and
  protocols only.

New domain code goes in `SunlineCore`; new UI goes in the app target. If you
find yourself importing SwiftUI into the package, or writing a solar/geo
calculation in a view, it is in the wrong layer.

## Project conventions

- **Language:** Swift 6 language mode with `SWIFT_STRICT_CONCURRENCY = complete`.
  Keep domain types `Sendable`.
- **Deployment target:** iOS 18.0.
- **Groups:** the app uses Xcode file-system-synchronized groups — files added
  to the `Sunline/` folder on disk appear in the project automatically; there is
  no need to edit `project.pbxproj` to register them.
- **Tests:** Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest.
  Every core module keeps at least one passing smoke test.
- **Simulator verification is not allowed to route around a defect.** If driving
  the running app needs a workaround to continue — scrolling from a margin to
  dodge a control that eats the gesture, relaunching the app to revive a dead
  screen, avoiding a button that misbehaves — that workaround **is the finding.**
  Stop, establish causation (the cheap test is `git stash` + rebuild to see
  whether it reproduces on the original), and report it before proceeding. Do not
  silently adapt your steps and carry on: a bug worked around in a verification
  pass is a bug shipped. This has bitten us — a timeline gesture that swallowed
  vertical scroll, and a navigation dead-end, were each worked around across
  multiple sessions and never reported.
- **Stubs:** unimplemented domain methods are marked with a `// TODO` and either
  `fatalError` (non-throwing) or throw `SunlineCoreError.notImplemented`.
- **Formatting:** `swift format` with the repo `.swift-format` (4-space indent,
  100-column lines). Run `make format`; CI enforces `make lint`.
- **Signing:** no development team is committed. Simulator and CI builds use
  `CODE_SIGNING_ALLOWED=NO`; set your own team locally for device builds.

## Test tolerances

When a test asserts numerical agreement (e.g. against a reference fixture):

- **Measure first, then bound.** Set the tolerance just above the measured
  deviation floor, and record the measured value in a comment next to the bound.
- **Never widen a bound to make a failing test pass** without first establishing
  the cause: truncation, conditioning, or a bug. Investigate, then decide.
- **Never shrink the tested domain** (drop rows, narrow the input range) to
  protect a bound.
- **Assert on the mean** (absolute or signed) alongside the max. The mean is the
  sensitive regressor; the max is the guard rail.
- **Name the mechanism.** Where a bound is loose because of ill-conditioning
  rather than error, say so in the comment and explain why.

## Commit conventions

- **Conventional Commits**, a single line, e.g. `feat: add flight-plan parser`.
- **No emoji.**
- **No co-author or attribution trailers of any kind.**
- Commit in logical increments, not one large commit.

## Common commands

```bash
make build   # build package + app
make test    # run the SunlineCore test suite
make format  # format sources in place
make lint    # verify formatting (used by CI)
```
