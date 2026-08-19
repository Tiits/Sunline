#!/usr/bin/env python3
"""Generate the WGS84 geodesic reference fixture for SunlineCore's Geo module.

This produces `geo_reference.json`, the ground-truth table that `GeoTests`
checks `SphericalGeodesy` against. It is an *independent* reference: it uses
geographiclib (Karney's algorithm — exact WGS84 geodesics), sharing no code
with the Swift port.

Sunline models the Earth as a SPHERE; the reference is the WGS84 ELLIPSOID.
The two disagree by a small, well-understood amount that grows with segment
length. This script both (a) emits per-segment ground truth for the tests and
(b) quantifies that sphere-vs-ellipsoid disagreement, so the decision to use a
sphere is recorded as a measurement rather than an assumption. See the
`sphere_vs_ellipsoid` block in the fixture metadata and the printout below.

For each segment we record:
  * geodesic_distance_m       — exact WGS84 geodesic length,
  * initial_bearing_deg       — forward azimuth at the origin (azi1), 0..360,
  * final_bearing_deg         — forward azimuth at the destination (azi2), 0..360,
  * points[fraction]          — lat, lon and the geodesic forward azimuth
                                (track) at that fraction of the arc length.

Conventions match the Swift side:
  * distances in metres; bearings degrees true, clockwise from north, 0..360;
  * longitudes in -180..180; fraction is of geodesic arc length, 0..1.

Run:  python3 tools/geo_reference.py
Requires: pip install geographiclib
"""

from __future__ import annotations

import json
import math
import os
from datetime import datetime, timezone

import geographiclib
from geographiclib.geodesic import Geodesic

GEOD = Geodesic.WGS84
E2 = GEOD.f * (2.0 - GEOD.f)  # WGS84 first eccentricity squared, e² = f(2−f)
NM = 1852.0  # metres per nautical mile (exact, international)
# SphericalGeodesy.earthRadius — IUGG mean radius R1 = (2a + b)/3, metres. Used
# only to express the sphere-vs-ellipsoid position error as an equivalent
# solar-elevation / timing error; the geodesic reference itself never uses it.
R_MEAN = 6_371_008.8

# Fractions of arc length at which interpolated points are sampled. 0 and 1 are
# included so the tests can assert the endpoints are returned exactly.
FRACTIONS = [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]


def norm360(deg: float) -> float:
    return deg % 360.0


# Segment grid. `spec` is either
#   ("to",  lat1, lon1, lat2, lon2)              — explicit endpoints, or
#   ("via", lat1, lon1, azimuth_deg, dist_nm)    — endpoint via Direct().
# The set spans: mid-latitude both hemispheres, antimeridian crossings, near-
# polar, short (tens of nm) and transoceanic, and E-W- vs N-S-dominant legs.
SEGMENTS = [
    ("london_moscow", "midlat_n_ew", ("to", 51.4706, -0.4619, 55.9736, 37.4125)),
    ("santiago_montevideo", "midlat_s_ew", ("to", -33.393, -70.786, -34.838, -56.031)),
    ("jfk_lhr", "transoceanic_nat", ("to", 40.6413, -73.7781, 51.4706, -0.4619)),
    ("tokyo_anchorage", "antimeridian_transoceanic", ("to", 35.5523, 139.7798, 61.1743, -149.9982)),
    ("nadi_apia", "antimeridian_short", ("to", -17.7554, 177.4434, -13.8300, -171.7513)),
    ("near_polar_n", "near_polar_n", ("to", 78.0, -40.0, 76.0, 120.0)),
    ("near_polar_s", "near_polar_s", ("to", -76.0, 10.0, -78.0, -150.0)),
    ("equator_eastwest", "equator_ew", ("via", 0.0, -10.0, 90.0, 400.0)),
    ("meridian_crossing_eq", "ns_meridian", ("to", -20.0, 30.0, 25.0, 30.0)),
    ("paris_short_hop", "short", ("via", 48.8566, 2.3522, 70.0, 45.0)),
    ("midlat_n_oblique_500", "midlat_n_oblique", ("via", 42.0, -100.0, 40.0, 500.0)),
    ("sydney_auckland", "midlat_s_transoceanic", ("to", -33.9461, 151.1772, -37.0082, 174.7850)),
    # Operational-regime legs: realistic waypoint spacing (100-500 nm) over a
    # lat x azimuth spread, so the interpolation and bearing bounds reflect the
    # true sphere-vs-WGS84 gap for legs the app actually interpolates rather than
    # only the near-symmetric equatorial/short rows above. E-W mid-latitude is
    # the worst orientation for the sphere gap.
    ("oper_midlat_n_ew_500", "operational", ("via", 45.0, -30.0, 90.0, 500.0)),
    ("oper_midlat_n_ne_500", "operational", ("via", 45.0, -30.0, 45.0, 500.0)),
    ("oper_midlat_n_ese_400", "operational", ("via", 55.0, 10.0, 110.0, 400.0)),
    ("oper_midlat_s_ew_300", "operational", ("via", -35.0, 150.0, 90.0, 300.0)),
    ("oper_highlat_n_ew_200", "operational", ("via", 60.0, -60.0, 90.0, 200.0)),
    ("oper_midlat_n_se_150", "operational", ("via", 40.0, 100.0, 135.0, 150.0)),
]


def resolve_endpoints(spec):
    kind = spec[0]
    if kind == "to":
        return spec[1], spec[2], spec[3], spec[4]
    if kind == "via":
        lat1, lon1, az, dist_nm = spec[1], spec[2], spec[3], spec[4]
        d = GEOD.Direct(lat1, lon1, az, dist_nm * NM)
        return lat1, lon1, d["lat2"], d["lon2"]
    raise ValueError(f"unknown spec kind {kind!r}")


def build_segment(name, category, spec):
    lat1, lon1, lat2, lon2 = resolve_endpoints(spec)
    inv = GEOD.Inverse(lat1, lon1, lat2, lon2)
    s12 = inv["s12"]
    line = GEOD.InverseLine(lat1, lon1, lat2, lon2)

    points = []
    min_pole_deg = 90.0
    for f in FRACTIONS:
        p = line.Position(f * s12)
        min_pole_deg = min(min_pole_deg, 90.0 - abs(p["lat2"]))
        points.append(
            {
                "fraction": f,
                "lat": p["lat2"],
                "lon": p["lon2"],
                "track_deg": norm360(p["azi2"]),
            }
        )

    return {
        "name": name,
        "category": category,
        "origin": {"lat": lat1, "lon": lon1},
        "destination": {"lat": lat2, "lon": lon2},
        "geodesic_distance_m": s12,
        "geodesic_distance_nm": s12 / NM,
        "initial_bearing_deg": norm360(inv["azi1"]),
        "final_bearing_deg": norm360(inv["azi2"]),
        "points": points,
    }, min_pole_deg


# --- Sphere-vs-ellipsoid quantification -------------------------------------
# Perpendicular cross-track separation between the SPHERICAL great circle
# Sunline flies and the true WGS84 geodesic through the same two endpoints.
# Endpoints coincide; the interior diverges. The sphere model matches
# SphericalGeodesy: geodetic latitude is converted to geocentric before it
# becomes the spherical polar angle (and back afterwards), so this quantifies
# the *implemented* sphere, not a naive geodetic-as-spherical one.


def _to_unit(lat_deg, lon_deg):
    lat = math.atan((1.0 - E2) * math.tan(math.radians(lat_deg)))  # geodetic → geocentric
    lon = math.radians(lon_deg)
    cl = math.cos(lat)
    return (cl * math.cos(lon), cl * math.sin(lon), math.sin(lat))


def _to_latlon(v):
    x, y, z = v
    n = math.sqrt(x * x + y * y + z * z)
    geocentric = math.asin(z / n)
    geodetic = math.atan(math.tan(geocentric) / (1.0 - E2))  # geocentric → geodetic
    return math.degrees(geodetic), math.degrees(math.atan2(y, x))


def _slerp(a, b, t):
    dot = max(-1.0, min(1.0, sum(p * q for p, q in zip(a, b))))
    omega = math.acos(dot)
    so = math.sin(omega)
    if so < 1e-12:
        return a
    s0 = math.sin((1.0 - t) * omega) / so
    s1 = math.sin(t * omega) / so
    return tuple(s0 * p + s1 * q for p, q in zip(a, b))


def _perp_distance_to_geodesic(lat, lon, line, s12):
    """Min WGS84 distance from (lat,lon) to geodesic `line`, via golden-section
    search on arc-length fraction (f is unimodal about the perpendicular foot)."""
    gr = (math.sqrt(5.0) - 1.0) / 2.0
    lo, hi = 0.0, 1.0

    def dist(u):
        p = line.Position(u * s12)
        return GEOD.Inverse(lat, lon, p["lat2"], p["lon2"])["s12"]

    c, d = hi - gr * (hi - lo), lo + gr * (hi - lo)
    fc, fd = dist(c), dist(d)
    for _ in range(60):
        if fc < fd:
            hi, d, fd = d, c, fc
            c = hi - gr * (hi - lo)
            fc = dist(c)
        else:
            lo, c, fc = c, d, fd
            d = lo + gr * (hi - lo)
            fd = dist(d)
    return min(fc, fd)


def _max_crosstrack(lat0, lon0, az, seg_m, n_samples=41):
    end = GEOD.Direct(lat0, lon0, az, seg_m)
    line = GEOD.InverseLine(lat0, lon0, end["lat2"], end["lon2"])
    s12 = line.s13
    a, b = _to_unit(lat0, lon0), _to_unit(end["lat2"], end["lon2"])
    worst = 0.0
    for i in range(1, n_samples):
        clat, clon = _to_latlon(_slerp(a, b, i / n_samples))
        worst = max(worst, _perp_distance_to_geodesic(clat, clon, line, s12))
    return worst


def quantify_sphere_vs_ellipsoid():
    lats = [0, 15, 30, 45, 60, 70, 80]
    azimuths = [0, 30, 45, 60, 90, 135]
    lengths_nm = [100, 200, 300, 400, 500]

    by_length = {}
    overall, overall_cfg = 0.0, None
    for Lnm in lengths_nm:
        worst_L = 0.0
        for lat0 in lats:
            for az in azimuths:
                d = _max_crosstrack(lat0, 0.0, az, Lnm * NM)
                worst_L = max(worst_L, d)
                if d > overall:
                    overall, overall_cfg = d, {"lat": lat0, "azimuth": az, "length_nm": Lnm}
        by_length[Lnm] = worst_L

    # A cross-track POSITION error d maps, in the worst orientation (aimed at the
    # sub-solar point), to a solar-elevation error of d/R radians; the timing
    # error is that over the sunset elevation rate.
    ang_deg = math.degrees(overall / R_MEAN)
    rate_deg_per_hr = 15.041 * math.cos(math.radians(45.0))  # ~mid-lat near-horizon
    timing_s = ang_deg / (rate_deg_per_hr / 3600.0)

    return {
        "method": (
            "max perpendicular cross-track between the spherical great circle "
            "(geodetic->geocentric latitude, then unit-vector slerp) and the true "
            "WGS84 geodesic through the same endpoints, over lat x azimuth grids "
            "at each segment length"
        ),
        "grid": {"latitudes_deg": lats, "azimuths_deg": azimuths, "lengths_nm": lengths_nm},
        "max_crosstrack_m_by_length_nm": {str(k): v for k, v in by_length.items()},
        "global_max_crosstrack_m": overall,
        "global_max_crosstrack_nm": overall / NM,
        "global_max_config": overall_cfg,
        "equivalent_elevation_error_deg": ang_deg,
        "equivalent_sunset_timing_error_s_midlat": timing_s,
    }, by_length, overall, overall_cfg, ang_deg, timing_s


def main() -> None:
    segments = []
    pole_notes = []
    for name, category, spec in SEGMENTS:
        seg, min_pole_deg = build_segment(name, category, spec)
        segments.append(seg)
        if category.startswith("near_polar"):
            pole_notes.append((name, min_pole_deg))

    sve, by_length, overall, overall_cfg, ang_deg, timing_s = quantify_sphere_vs_ellipsoid()

    a = GEOD.a
    f = GEOD.f
    b = a * (1.0 - f)
    metadata = {
        "description": (
            "WGS84 geodesic reference for validating SunlineCore's Geo module. "
            "Generated with geographiclib (Karney's exact geodesics). Do not edit "
            "by hand; regenerate with tools/geo_reference.py."
        ),
        "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "geographiclib_version": geographiclib.__version__,
        "ellipsoid": "WGS84",
        "wgs84_semi_major_axis_m": a,
        "wgs84_semi_minor_axis_m": b,
        "wgs84_flattening": f,
        "sphere_model_radius_m": R_MEAN,
        "conventions": {
            "distance": "metres, exact WGS84 geodesic length",
            "bearing_deg": "degrees true, clockwise from north, 0..360",
            "longitude_deg": "-180..180",
            "fraction": "of geodesic arc length, 0..1",
            "track_deg": "geodesic forward azimuth at the sampled point",
        },
        "fractions": FRACTIONS,
        "sphere_vs_ellipsoid": sve,
        "counts": {"segments": len(segments)},
    }

    out = {"metadata": metadata, "segments": segments}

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
            "geo_reference.json",
        )
    )
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w") as fh:
        json.dump(out, fh, indent=1, sort_keys=False)
        fh.write("\n")

    print(f"geographiclib {geographiclib.__version__}, ellipsoid WGS84 (a={a}, 1/f={1/f:.9f})")
    print(f"wrote {len(segments)} segments -> {out_path}")
    print("\nsegment summary:")
    for s in segments:
        print(
            f"  {s['name']:24s} {s['category']:26s} "
            f"{s['geodesic_distance_nm']:8.1f} nm  "
            f"brg {s['initial_bearing_deg']:6.1f}->{s['final_bearing_deg']:6.1f}"
        )
    if pole_notes:
        print("\nnear-polar min approach to a pole (deg of latitude from 90):")
        for name, mp in pole_notes:
            print(f"  {name:24s} closest {mp:.2f} deg from the pole")

    print("\nsphere-vs-WGS84 max cross-track by segment length:")
    for Lnm, m in by_length.items():
        print(f"  {Lnm:4d} nm : {m:7.2f} m = {m/NM:.5f} nm")
    cfg = overall_cfg
    print(
        f"  GLOBAL MAX {overall:.2f} m = {overall/NM:.5f} nm "
        f"(lat={cfg['lat']}, az={cfg['azimuth']}, {cfg['length_nm']} nm)"
    )
    print(
        f"  => elevation error {ang_deg*3600:.3f} arcsec "
        f"= sunset-timing error ~{timing_s*1000:.0f} ms (mid-lat rate)"
    )


if __name__ == "__main__":
    main()
