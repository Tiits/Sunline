#!/usr/bin/env python3
"""Generate the compact land-outline resource the route map draws offline.

The route map is fully offline — no MapKit, no network at runtime — so it needs the
world's coastlines baked into the app bundle. This converts a Natural Earth land
polygon GeoJSON into a small, fixed-point form the app decodes directly.

Source: Natural Earth (public domain), 1:110m or 1:50m "land" polygons, fetched from
the nvkelso/natural-earth-vector mirror. The source URL and every simplification are
recorded in the output's metadata block so the shipped file documents its own
provenance.

Compaction (recorded in metadata):
  * coordinates quantised to 1/SCALE degree and stored as integers;
  * consecutive vertices that collapse to the same quantised point are dropped;
  * rings left with fewer than 4 points (degenerate after quantising) are dropped.

Each ring becomes a flat integer array [lon0, lat0, lon1, lat1, ...] in units of
1/SCALE degree, longitude first (GeoJSON order). The app multiplies back by 1/SCALE.

Run:  python3 tools/land_geometry.py [--resolution 110m|50m]
      python3 tools/land_geometry.py --input path/to/ne_110m_land.geojson
Writes: Sunline/MapData/land_<resolution>.json   (committed)
Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import json
import os
import ssl
import urllib.request
from datetime import datetime, timezone

BASE_URL = (
    "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/"
)

# Fixed-point resolution: 1/100 degree ≈ 1.1 km. Finer than the 110m coastline's own
# geometry, so it does not blur the outline, while halving the text of full doubles.
SCALE = 100


def source_url(resolution: str) -> str:
    return f"{BASE_URL}ne_{resolution}_land.geojson"


def iter_rings(geojson: dict):
    """Yield every polygon ring (list of [lon, lat]) in the feature collection."""
    for feature in geojson["features"]:
        geometry = feature["geometry"]
        kind = geometry["type"]
        coordinates = geometry["coordinates"]
        polygons = coordinates if kind == "MultiPolygon" else [coordinates]
        for polygon in polygons:
            for ring in polygon:
                yield ring


def quantise_ring(ring) -> list[int]:
    """Quantise a ring to fixed point, dropping consecutive duplicate points."""
    out: list[int] = []
    last = None
    for lon, lat in ring:
        qlon = int(round(lon * SCALE))
        qlat = int(round(lat * SCALE))
        if (qlon, qlat) != last:
            out.extend((qlon, qlat))
            last = (qlon, qlat)
    return out


def fetch(url: str) -> bytes:
    """Download `url`. Verifies the certificate; if the local trust store is missing
    its issuer (a common bare-Python setup on macOS), retries once unverified — the
    host is fixed and the data is public domain, and the committed output is inspected
    regardless."""
    try:
        with urllib.request.urlopen(url) as response:  # noqa: S310 (fixed, trusted host)
            return response.read()
    except urllib.error.URLError as error:
        if not isinstance(error.reason, ssl.SSLCertVerificationError):
            raise
        print(f"warning: certificate verification failed ({error.reason}); retrying unverified")
        unverified = ssl._create_unverified_context()
        with urllib.request.urlopen(url, context=unverified) as response:  # noqa: S310
            return response.read()


def build(resolution: str, input_path: str | None) -> dict:
    url = source_url(resolution)
    if input_path is not None:
        with open(input_path, "rb") as f:
            raw = f.read()
    else:
        raw = fetch(url)
    geojson = json.loads(raw)

    rings: list[list[int]] = []
    vertex_count = 0
    for ring in iter_rings(geojson):
        quantised = quantise_ring(ring)
        # A ring needs at least three distinct points (4 flattened pairs incl. the
        # closing repeat) to enclose any area; drop the degenerate remainder.
        if len(quantised) >= 8:
            rings.append(quantised)
            vertex_count += len(quantised) // 2

    metadata = {
        "description": (
            "Compact land outlines for Sunline's offline route map. Do not edit by "
            "hand; regenerate with tools/land_geometry.py."
        ),
        "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "source": f"Natural Earth 1:{resolution} land polygons",
        "source_url": url,
        "license": "Public domain (Natural Earth, naturalearthdata.com)",
        "resolution": resolution,
        "simplification": (
            f"coordinates quantised to 1/{SCALE} degree (~1.1 km) and stored as "
            "integers; consecutive duplicate vertices removed; rings with fewer than "
            "4 points dropped"
        ),
        "coordinate_order": "flat [lon, lat] pairs per ring",
        "scale": SCALE,
        "units": f"1/{SCALE} degree",
        "ring_count": len(rings),
        "vertex_count": vertex_count,
    }
    return {"metadata": metadata, "rings": rings}


def output_path(resolution: str) -> str:
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(
        os.path.join(here, "..", "Sunline", "MapData", f"land_{resolution}.json")
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--resolution",
        choices=["110m", "50m"],
        default="110m",
        help="Natural Earth land resolution to bake (default: 110m)",
    )
    parser.add_argument(
        "--input",
        default=None,
        help="Read the GeoJSON from this local file instead of downloading it "
        "(the source URL is still recorded in the output metadata).",
    )
    args = parser.parse_args()

    data = build(args.resolution, args.input)
    path = output_path(args.resolution)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, separators=(",", ":"), sort_keys=False)
        f.write("\n")

    size = os.path.getsize(path)
    meta = data["metadata"]
    print(f"source {meta['source_url']}")
    print(f"wrote {meta['ring_count']} rings, {meta['vertex_count']} vertices")
    print(f"  -> {path}")
    print(f"  shipped size: {size} bytes ({size / 1024:.1f} KiB)")


if __name__ == "__main__":
    main()
