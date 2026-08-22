# Sunline

Sunline is an iOS/iPadOS app (SwiftUI) that computes **when and where sunrise
and sunset occur during a flight**. Given a flight plan — a series of waypoints
with latitude, longitude, estimated time of arrival, and flight level — it works
out the solar horizon crossings along the route and reports the Sun's bearing
relative to the aircraft's track.

> **Status:** structural scaffolding. The domain layer defines the full shape of
> the problem (value types and protocols) but the calculations are still `TODO`
> stubs. The project builds and the test suite is green.

## The altitude-corrected sunset problem

Sunrise and sunset tables assume an observer at sea level. An aircraft at cruise
is not: from FL350 (about 10.7 km) the geometric horizon is depressed several
degrees below the astronomical horizon — the *dip of the horizon*. Because the
horizon has fallen away, the Sun clears it earlier in the morning and stays
above it later in the evening than a ground observer at the same position would
see.

Sunline accounts for this dip together with the Sun's apparent path so that the
predicted event times, positions, and relative bearing match what a crew
actually sees out of the window — not what a sea-level almanac predicts.

## Architecture

Two layers, with a hard boundary between them:

- **`Packages/SunlineCore`** — a local Swift package holding all domain logic
  (solar position, geodesy, flight-plan models and parsing). It imports **no UI
  framework** and is testable with `swift test`, no simulator required.
- **`Packages/SunlineImport`** — a local, Apple-platforms-only Swift package for
  ingesting operator paperwork. It holds only the PDFKit-backed extraction (PDF →
  positioned text); the pure text-to-structure parsing lives in `SunlineCore`, so
  it stays testable without a PDF. This split keeps PDFKit out of the domain layer.
- **The app target (`Sunline/`)** — SwiftUI views, view models, and app
  lifecycle. It depends on `SunlineCore` and contains **no astronomy or geodesy
  code**.

See [docs/architecture.md](docs/architecture.md) for the full breakdown.

## Prerequisites

- macOS with **Xcode 16 or later** (the project uses file-system-synchronized
  groups and Swift 6; it was created with Xcode 26).
- Targets **iOS 18.0** and builds in **Swift 6 language mode** with complete
  strict concurrency.
- Command-line workflow additionally uses `make` and the `swift format` tool
  bundled with the Swift 6 toolchain.

## Getting started

```bash
git clone <your-remote-url> Sunline
cd Sunline
open Sunline.xcodeproj
```

In Xcode, select the **Sunline** scheme and an iOS Simulator (e.g. iPhone 16),
then press **Run** (⌘R).

> For a signed build on a physical device, set your own development team in
> **Signing & Capabilities** — the project intentionally ships without one.

## Development

All common tasks are in the [`Makefile`](Makefile):

```bash
make build   # build the SunlineCore + SunlineImport packages and the app
make test    # run both package test suites (Swift Testing, no simulator)
make format  # format all Swift sources in place
make lint    # check formatting without modifying files
```

The core package can also be driven directly:

```bash
swift test --package-path Packages/SunlineCore
```

## OFP import

Sunline can ingest an airline **Operational Flight Plan** (OFP) PDF, transcribe
its Main Route table into faithful raw waypoint rows (Part 1: extraction), and
**reconcile** those rows into a `FlightPlan` (Part 2a). The pipeline is split so it
is both testable and safe to keep in the repo:

- `SunlineImport` turns the PDF into geometry-faithful **positioned text** with
  PDFKit's selection engine (`PDFPage.string` loses column association; a
  whitelist redactor then keeps only non-sensitive regions).
- `SunlineCore` parses that positioned text into raw rows, header fields, and the
  verbatim Route Summary / ATC blocks — pure Swift, no PDFKit — then reconciles
  them into a resolved document and a `FlightPlan`.

### Reconciliation (Part 2a)

`OFPReconciler` turns the faithful raw rows into a resolved `OFPReconciledDocument`,
which `OFPFlightPlanBuilder` maps onto a `FlightPlan`. It does three things and
**guesses at nothing**:

- **Decodes the oceanic designators.** The Main Route table abbreviates them
  (`H4750`, `4940N`) while the Route Summary spells them in full
  (`4730N05000W`, `49N040W`). The two sequences are matched by order and the
  decode is guarded three independent ways — equal counts, the shorthand's own
  digits against the full form, and each decoded point's distance to a resolved
  neighbour against the OFP's printed leg distance — so a bad match fails loudly
  rather than producing a plausible wrong point. The decoder handles the general
  ICAO form (whole and half degrees, both hemispheres), not only the four in this
  route.
- **Resolves the terminals.** The departure is the OFP's own page-1 airport box
  (a header field). The destination is named by ICAO only, so its coordinate and
  field elevation are looked up in a committed airport table — the one external
  dependency in the whole pipeline.
- **Reclassifies the ground rows** to `GND` at field elevation, so the climb-out
  and descent close to the runway.

There is **no dead reckoning** here: named fixes with no printed coordinate stay
unresolved, and the plan keeps its gaps, each carrying a `√(L²−D²)/2` position
bound (departure ≈ 17.3 nm, Europe ≈ 97.6 nm, arrival ≈ 22.0 nm on the LX19
plan). Resolving those is Part 2b.

The end-to-end check runs the solar event finder over the reconstructed plan and
asserts the **byte-identical** LX19 acceptance string — PDF in, correct answer
out.

### The airport table

The destination lookup uses a compact table baked into `SunlineCore`
(`Resources/airports.json`, ~640 KiB, ~19 800 airports), generated from the
public-domain [OurAirports](https://ourairports.com/data/) `airports.csv` by
`tools/airport_table.py`. The filter — a valid four-letter ICAO ident and not
`closed`, *not* requiring scheduled service — and the source URL are recorded in
the file's own metadata block. Regenerate it with:

```bash
python3 tools/airport_table.py
```

OurAirports and an OFP need not agree: for LSZH, OurAirports gives
47.458056 / 8.548056 / 1417 ft while the AIP ARP is cited as 47.4647 / 8.5492 /
1416 ft — about 0.4 nm apart. Sunline uses OurAirports and reports the difference
rather than silently picking; the point is on the ground at the flight's end,
where the horizon dip is zero, so it cannot move any event time.

### The reference PDF is not committed

The reference OFP (Swiss LX19, KEWR→LSZH) is marked **Classification: Internal**
and is **never committed**. It is expected, gitignored, at:

```
Fixtures/local/LX19_OFP.pdf
```

Without it the repository still builds and every test passes: the extraction test
in `SunlineImport` **skips cleanly** when the file is absent. What *is* committed
is a redacted intermediate — `Packages/SunlineCore/Tests/SunlineCoreTests/Fixtures/lx19_ofp.postext.json`,
the positioned text of the Main Route region plus the whitelisted header, Route
Summary and ATC Items 7–16 — with the fuel columns, the ATC Item 18 trailer
(registration, SELCAL, Mode S code, ops phone), and everything else dropped. The
parsing tests run off that fixture and always execute; a canary test asserts the
fixture leaks no sensitive token.

### Regenerating the committed fixture

With the PDF in place, regenerate the committed positioned-text fixture after an
intentional change to the extractor or redactor:

```bash
OFP_REGEN=1 swift test --package-path Packages/SunlineImport \
  --filter "reproduces the committed fixture"
```

### iOS parity

Extraction goes through PDFKit's **layout engine**, which is a different
implementation on iOS than on macOS, and `swift test` only runs on macOS. To
confirm the target platform reproduces the same fixture, compile the pipeline
for the simulator and diff its output:

```bash
tools/verify_ios_extraction.sh "iPhone 16"
```

It skips cleanly without the local PDF. A first-class iOS unit-test target
belongs with the import UI in a later part; until then this is the parity check.

## Continuous integration

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs the package build,
the test suite, the format check, and an unsigned app build on a macOS runner
for every push and pull request.

## License

Released under the [MIT License](LICENSE).
