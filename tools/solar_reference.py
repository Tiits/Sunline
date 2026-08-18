#!/usr/bin/env python3
"""Generate the Skyfield reference fixture for SunlineCore's Solar module.

This produces `solar_reference.json`, the ground-truth table that
`SolarEphemerisTests` checks the Swift implementation against. It is an
*independent* reference: it uses Skyfield with a pinned JPL ephemeris kernel,
sharing no code with the Swift port.

Two kinds of rows are emitted, so that ephemeris errors and coordinate-transform
errors fail independently:

  * "altaz"     — topocentric geometric (unrefracted) elevation and azimuth for a
                  spread of locations, dates and times of day.
  * "ephemeris" — geocentric apparent declination, right ascension, equation of
                  time and Earth–Sun distance, as a function of time only (no
                  observer location, hence no parallax).

Conventions match the Swift side:
  * elevation: geometric (airless), degrees;
  * azimuth: degrees true, clockwise from north, 0..360;
  * declination / right ascension: apparent, true equator & equinox of date;
  * equation of time: minutes of time, apparent minus mean solar time.

Run:  python3 tools/solar_reference.py
The ephemeris kernel is cached under ~/.cache and is NOT committed.
"""

from __future__ import annotations

import hashlib
import json
import os
from datetime import datetime, timezone

import numpy as np
import skyfield
from skyfield import nutationlib
from skyfield.api import Loader, wgs84

# --- Pinned inputs (recorded into the fixture metadata) ---------------------
EPHEMERIS = "de421.bsp"
CACHE_DIR = os.path.join(os.path.expanduser("~"), ".cache", "sunline-skyfield")

# Fixed sampling grid — deterministic, no randomness.
LOCATIONS = [
    # (name, latitude_deg, longitude_deg)
    ("equator_prime", 0.0, 0.0),
    ("equator_east", 0.0, 100.0),
    ("paris_midlat_n", 48.8566, 2.3522),
    ("los_angeles_midlat_n", 34.0522, -118.2437),
    ("sydney_midlat_s", -33.8688, 151.2093),
    ("svalbard_arctic", 78.2232, 15.6267),
    ("rovaniemi_arctic", 66.5039, 25.7294),
    ("antarctic", -75.0, 0.0),
    ("reykjavik_high_n", 64.1466, -21.9426),
]

# Dates are spread across several years and all seasons on purpose: the compact
# series' truncation error is quasi-periodic, and sampling many years lets it
# average toward zero so that any residual mean signals a real constant offset,
# not a one-year sampling artefact. Solstices and equinoxes anchor the extremes.
DATES = [
    (2021, 3, 20),  # March equinox
    (2021, 6, 21),  # June solstice
    (2021, 9, 23),  # September equinox
    (2021, 12, 21),  # December solstice
    (2022, 2, 11),  # equation of time minimum
    (2022, 5, 5),
    (2022, 8, 18),
    (2022, 11, 3),  # equation of time maximum
    (2023, 1, 4),  # near perihelion (largest semi-diameter)
    (2023, 4, 15),
    (2023, 7, 4),  # near aphelion (smallest semi-diameter)
    (2023, 10, 25),
    (2024, 3, 20),  # March equinox
    (2024, 6, 20),  # June solstice
    (2024, 9, 22),  # September equinox
    (2024, 12, 21),  # December solstice
    (2025, 1, 4),  # near perihelion
    (2025, 2, 11),  # equation of time minimum
    (2025, 6, 21),  # June solstice
    (2025, 7, 4),  # near aphelion
    (2025, 9, 22),  # September equinox
    (2025, 11, 3),  # equation of time maximum
    (2025, 12, 21),  # December solstice
    (2026, 5, 10),
]

HOURS_UTC = [0, 4, 8, 12, 16, 20]

# Sun's geometric mean longitude L0 (Meeus 25.2). This is the *definition* of the
# fictitious mean sun, not a quantity under test; it is used only to build the
# equation-of-time reference from Skyfield's independent apparent right ascension.
def mean_longitude_deg(jd_tt: float) -> float:
    t = (jd_tt - 2451545.0) / 36525.0
    return 280.46646 + 36000.76983 * t + 0.0003032 * t * t


def equation_of_time_minutes(t, apparent_ra_deg: float) -> float:
    """Equation of time via Meeus 28.1: E = L0 - 0.0057183 - alpha + dpsi*cos(eps).

    Uses Skyfield's apparent right ascension (independent) plus its rigorous
    nutation and obliquity, so the reference is the "smooth" equation of time
    that Meeus's series (28.3, used on the Swift side) approximates. The
    +dpsi*cos(eps) term removes the nutation that is present in the apparent RA,
    referencing E to the mean equinox.
    """
    jd_tt = t.tt
    # Skyfield nutation is in units of 1e-7 arcseconds.
    dpsi_arcsec = nutationlib.iau2000b(jd_tt)[0] / 1e7
    deps_arcsec = nutationlib.iau2000b(jd_tt)[1] / 1e7
    mean_obliquity_arcsec = nutationlib.mean_obliquity(t.tdb)
    true_obliquity_rad = np.radians((mean_obliquity_arcsec + deps_arcsec) / 3600.0)
    dpsi_deg = dpsi_arcsec / 3600.0

    e_deg = (
        mean_longitude_deg(jd_tt)
        - 0.0057183
        - apparent_ra_deg
        + dpsi_deg * np.cos(true_obliquity_rad)
    )
    # Wrap into -180..180 before converting to minutes (1 degree = 4 minutes).
    e_deg = (e_deg + 180.0) % 360.0 - 180.0
    return 4.0 * e_deg


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    os.makedirs(CACHE_DIR, exist_ok=True)
    load = Loader(CACHE_DIR)
    eph = load(EPHEMERIS)
    ts = load.timescale()
    sun = eph["sun"]
    earth = eph["earth"]

    altaz_rows = []
    for name, lat, lon in LOCATIONS:
        observer = earth + wgs84.latlon(lat, lon)
        for (year, month, day) in DATES:
            for hour in HOURS_UTC:
                t = ts.utc(year, month, day, hour, 0, 0)
                # Topocentric apparent position; no pressure -> no refraction, so
                # this is the geometric (airless) elevation.
                alt, az, _ = observer.at(t).observe(sun).apparent().altaz()
                altaz_rows.append(
                    {
                        "location": name,
                        "latitude_deg": lat,
                        "longitude_deg": lon,
                        "utc": t.utc_iso(),
                        "elevation_deg": float(alt.degrees),
                        "azimuth_deg": float(az.degrees),
                    }
                )

    ephemeris_rows = []
    for (year, month, day) in DATES:
        for hour in HOURS_UTC:
            t = ts.utc(year, month, day, hour, 0, 0)
            astrometric = earth.at(t).observe(sun).apparent()
            ra, dec, distance = astrometric.radec(epoch="date")
            ra_deg = float(ra._degrees)
            ephemeris_rows.append(
                {
                    "utc": t.utc_iso(),
                    "declination_deg": float(dec.degrees),
                    "right_ascension_deg": ra_deg,
                    "equation_of_time_min": float(equation_of_time_minutes(t, ra_deg)),
                    "distance_au": float(distance.au),
                }
            )

    kernel_path = os.path.join(CACHE_DIR, EPHEMERIS)
    metadata = {
        "description": (
            "Reference solar positions generated with Skyfield for validating "
            "SunlineCore's Solar module. Do not edit by hand; regenerate with "
            "tools/solar_reference.py."
        ),
        "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "skyfield_version": skyfield.__version__,
        "ephemeris_kernel": EPHEMERIS,
        "ephemeris_sha256": sha256(kernel_path),
        "delta_t_source": "Skyfield built-in (IERS + long-term model)",
        "conventions": {
            "elevation_deg": "geometric (airless, unrefracted), topocentric",
            "azimuth_deg": "degrees true, clockwise from north, 0..360",
            "declination_deg": "geocentric apparent, true equator & equinox of date",
            "right_ascension_deg": "geocentric apparent, of date, 0..360",
            "equation_of_time_min": "minutes of time, apparent minus mean solar time",
            "distance_au": "Earth-Sun distance, AU",
        },
        "counts": {"altaz": len(altaz_rows), "ephemeris": len(ephemeris_rows)},
    }

    out = {"metadata": metadata, "altaz": altaz_rows, "ephemeris": ephemeris_rows}

    here = os.path.dirname(os.path.abspath(__file__))
    out_path = os.path.normpath(
        os.path.join(
            here,
            "..",
            "Packages",
            "SunlineCore",
            "Tests",
            "SunlineCoreTests",
            "Fixtures",
            "solar_reference.json",
        )
    )
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w") as f:
        json.dump(out, f, indent=1, sort_keys=False)
        f.write("\n")

    print(f"skyfield {skyfield.__version__}, kernel {EPHEMERIS}")
    print(f"wrote {len(altaz_rows)} altaz + {len(ephemeris_rows)} ephemeris rows")
    print(f"  -> {out_path}")

    # Spot checks printed for the operator (not part of the fixture).
    eot = {(r["utc"][:10]): r["equation_of_time_min"] for r in ephemeris_rows}
    print("equation-of-time spot checks (expect ~ +16.4 early Nov, ~ -14.2 mid Feb):")
    for day in ("2025-11-03", "2025-02-11"):
        if day in eot:
            print(f"  {day}: {eot[day]:+.2f} min")


if __name__ == "__main__":
    main()
