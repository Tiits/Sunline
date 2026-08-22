#!/usr/bin/env python3
"""Generate the compact airport table Sunline uses to resolve a flight plan's
destination (and any alternate) to a coordinate and field elevation.

The only external dependency in the whole OFP pipeline is the arrival terminal:
an OFP prints the departure airport's reference point in its page-1 box, but the
destination is named by ICAO alone, so its position must come from an airport
database. This bakes a small, offline table into SunlineCore so import needs no
network at runtime.

Source: OurAirports (public domain, https://ourairports.com/data/), the
`airports.csv` snapshot mirrored at davidmegginson.github.io. The source URL and
the exact filter are recorded in the output's metadata block, so the shipped file
documents its own provenance.

Filter (recorded in metadata):
  * the row must have a valid four-letter ICAO ident — taken from the `icao_code`
    column, falling back to `ident` when that column is blank but `ident` is
    itself a four-letter ICAO code;
  * the airport must not be `closed`.

It deliberately does NOT filter on `scheduled_service`: an OFP destination or
alternate need not carry scheduled service, and dropping such an airport would
make a real flight fail to import.

Each airport becomes `"ICAO": [latitude_deg, longitude_deg, elevation_ft]` in
signed decimal degrees (N/E positive); `elevation_ft` is null when the source
leaves it blank.

Run:    python3 tools/airport_table.py
        python3 tools/airport_table.py --input path/to/airports.csv
Writes: Packages/SunlineCore/Sources/SunlineCore/Resources/airports.json (committed)
Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import os
import re
import ssl
import urllib.error
import urllib.request
from datetime import datetime, timezone

SOURCE_URL = "https://davidmegginson.github.io/ourairports-data/airports.csv"

# A location indicator is four letters (ICAO Doc 7910). OurAirports stores a few
# non-conforming values in `icao_code`; requiring exactly [A-Z]{4} keeps the key
# space to genuine ICAO codes an OFP could name.
ICAO_RE = re.compile(r"^[A-Z]{4}$")


def fetch(url: str) -> bytes:
    """Download `url`. Verifies the certificate; if the local trust store is
    missing its issuer (a common bare-Python setup on macOS), retries once
    unverified — the host is fixed and the data is public domain, and the
    committed output is inspected regardless."""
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


def icao_key(row: dict) -> str | None:
    """The row's ICAO location indicator, or None if it has no valid one."""
    code = row.get("icao_code", "").strip().upper()
    if ICAO_RE.match(code):
        return code
    ident = row.get("ident", "").strip().upper()
    if ICAO_RE.match(ident):
        return ident
    return None


def build(input_path: str | None) -> dict:
    if input_path is not None:
        with open(input_path, "rb") as f:
            raw = f.read()
    else:
        raw = fetch(SOURCE_URL)

    reader = csv.DictReader(io.StringIO(raw.decode("utf-8")))
    airports: dict[str, list] = {}
    total = 0
    for row in reader:
        total += 1
        key = icao_key(row)
        if key is None or row.get("type", "").strip() == "closed":
            continue
        try:
            latitude = round(float(row["latitude_deg"]), 6)
            longitude = round(float(row["longitude_deg"]), 6)
        except (KeyError, ValueError):
            continue
        elevation_raw = row.get("elevation_ft", "").strip()
        elevation = int(elevation_raw) if re.fullmatch(r"-?\d+", elevation_raw) else None
        # First writer wins: rows are unique per ICAO in the source, but guard
        # against a duplicate silently overwriting a real airport.
        airports.setdefault(key, [latitude, longitude, elevation])

    metadata = {
        "description": (
            "Compact airport table for resolving an OFP destination/alternate to a "
            "coordinate and field elevation. Do not edit by hand; regenerate with "
            "tools/airport_table.py."
        ),
        "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "source": "OurAirports airports.csv",
        "source_url": SOURCE_URL,
        "license": "Public domain (OurAirports, ourairports.com/data/)",
        "filter": (
            "valid four-letter ICAO ident (icao_code, else a four-letter ident) and "
            "type != closed; scheduled_service intentionally NOT required"
        ),
        "fields": "ICAO -> [latitude_deg, longitude_deg, elevation_ft]; N/E positive; "
        "elevation_ft null when the source is blank",
        "source_rows": total,
        "airport_count": len(airports),
    }
    return {"metadata": metadata, "airports": airports}


def output_path() -> str:
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(
        os.path.join(
            here, "..", "Packages", "SunlineCore", "Sources", "SunlineCore",
            "Resources", "airports.json",
        )
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--input",
        default=None,
        help="Read airports.csv from this local file instead of downloading it "
        "(the source URL is still recorded in the output metadata).",
    )
    args = parser.parse_args()

    data = build(args.input)
    path = output_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, separators=(",", ":"), sort_keys=True, ensure_ascii=False)
        f.write("\n")

    size = os.path.getsize(path)
    meta = data["metadata"]
    print(f"source {meta['source_url']}")
    print(f"kept {meta['airport_count']} airports of {meta['source_rows']} source rows")
    print(f"  -> {path}")
    print(f"  shipped size: {size} bytes ({size / 1024:.1f} KiB, {size / 1e6:.2f} MB)")


if __name__ == "__main__":
    main()
