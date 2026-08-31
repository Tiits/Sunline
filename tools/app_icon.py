#!/usr/bin/env python3
"""Generate app-icon artwork as flat SVG layers for assembly in Icon Composer.

The mark is a Sun on the horizon, half-submerged — a shape that reads as *both*
sunrise and sunset, which is exactly what Sunline computes. The chosen framing is
the **Open** variant (no frame; the icon's own rounded silhouette is the window),
with a **shallow curved horizon** — the way Earth's limb appears from cruise
altitude. That curvature *is* the horizon dip this whole app corrects for, so it
means something rather than being decoration.

Two aperture variants are still emitted for reference (an outer neutral "cabin
wall" with a deeply inset rounded aperture — the frame is negative space between
two filled shapes, never a stroke):
  B. aperture, straight horizon.
  C. aperture, curved horizon.

Design constraints this file is built around:
  * It must read at 60 pt, not just 1024. The shape is large and centred.
  * It must survive being flattened to a single tint (iOS 26 tinted / clear
    icons discard colour). The *shape* carries the design — three flat regions
    ordered by luminance, no gradient doing structural work. The preview sheet
    renders a luminance-flattened copy of every variant so this can be judged.
  * Icon Composer applies its own mask, so the background layers are full-bleed
    1024x1024 squares (no rounded corners of our own) and all meaningful content
    sits inside the central ~80%.

The palette is a dusk / dawn scene ordered by LUMINANCE: iOS 26's tinted and clear
variants discard colour, so the amber Sun is made the single brightest region (the
sky is dark, not pale) or it flattens to an invisible dark disc at 60 pt. The
script prints a luminance check and refuses to finish if the Sun is not brightest.

Layer model (Icon Composer stacks these back-to-front):
  1. background  — opaque full field. For A it is the dusk sky; for B/C it is the
                   cabin wall with the dusk-sky aperture painted into it.
  2. sun         — the amber disc, the brightest region. A *whole* disc: its lower
                   half is occluded by the ground layer above it, which makes it
                   read as "half-submerged" rather than "resting on."
  3. ground      — the night ground/sea. Its TOP EDGE is the horizon; painting it
                   last is what submerges the Sun. Split here (not merged into the
                   background) precisely so it can occlude the Sun that sits
                   between the two.

Run:    python3 tools/app_icon.py
Writes: tools/app_icon/*.svg        (per-variant background + sun + ground layers)
        tools/app_icon/preview.html (the judging sheet: every variant at 60 pt, a
                                     luminance check, the chosen Open variant at
                                     1024/180/60 pt, and a curve-amount dial)
        tools/app_icon/README.md    (layer inventory + stacking order)
Also, if Sunline/AppIcon.icon/Assets/ exists, the chosen Open layers are copied
there so the shipped app icon stays in sync with these sources.
Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import os
import shutil
from datetime import datetime, timezone

# ---------------------------------------------------------------------------
# Parameters — iterate here numerically rather than by redrawing.
# ---------------------------------------------------------------------------

CANVAS = 1024  # master icon side, in points.

# Palette. A dusk / dawn scene. The ordering is chosen by LUMINANCE, not just hue:
# iOS 26's tinted and clear icon variants discard colour and keep only luminance,
# so the Sun must be the single brightest region by a wide margin or it vanishes
# once flattened. That is why the sky is dark, not cream — an amber Sun on a pale
# sky flattens to a dark disc on a light field (invisible at 60 pt). See the
# luminance check printed by this script and the ranking on the preview sheet.
#   SUN    — the app accent (light appearance), sRGB(0.961, 0.639, 0.129).
#            Sunline/Assets.xcassets/AccentColor.colorset. The brightest region.
#   SKY    — deep dusk/dawn indigo-blue. Started from the map's night side and
#            lifted toward a twilight blue; kept dark so the Sun stays brightest.
#   GROUND — near-black night ground (the silhouette below the horizon), a touch
#            of indigo rather than dead black so it belongs to the app's palette.
#            Darker than SKY, as a land/sea silhouette is at dusk.
#   WALL   — a neutral warm grey for the cabin wall (aperture variants only). Not
#            an app colour: a frame, mid-luminance and below the Sun, so the Sun is
#            still the brightest region in those variants too.
# SKY_DARK is not used by the SVGs; it is the modest deepening the shipped .icon
# applies for the Dark appearance (a slightly deeper SKY, the same picture — not a
# different one). Recorded here so the icon's Dark fill stays reproducible.
SUN = "#F5A321"
SKY = "#202B5E"
GROUND = "#0B0D1A"
WALL = "#877D71"
SKY_DARK = "#161E42"

# Scene geometry. Fractions of CANVAS unless noted.
SUN_RADIUS = 0.215  # Sun disc radius.
HORIZON_Y = 0.560  # y of the horizon at its edges; the Sun's centre sits on it.
HORIZON_SAGITTA = 0.040  # how far the arc's centre rises above its edges. Applies
#                          to the Open (A) and curved-aperture (C) variants. 0 is a
#                          straight horizon; ~0.04 is a slight cruise-altitude bow.

# Curve amounts previewed side-by-side for the Open variant, so "slightly" can be
# chosen numerically. The one equal to HORIZON_SAGITTA is flagged "current".
CURVE_CHOICES = [0.0, 0.025, 0.040, 0.055, 0.075]

# Aperture geometry (variants B and C only).
APERTURE_INSET = 0.135  # inset of the aperture from each icon edge.
APERTURE_RADIUS = 0.160  # aperture corner radius, as a fraction of its own side.

# iOS icon-grid corner radius as a fraction of the side (~squircle), used only to
# *preview* Icon Composer's mask on the judging sheet.
MASK_RADIUS_FRACTION = 0.2237


# ---------------------------------------------------------------------------
# Derived geometry
# ---------------------------------------------------------------------------


def _sun_center_y(sagitta: float) -> float:
    """The Sun sits centred on the horizon; on a curved horizon that is the arc's
    raised centre point. ``sagitta`` is a fraction of CANVAS (0 = straight)."""
    return HORIZON_Y * CANVAS - sagitta * CANVAS


def _aperture_rect() -> tuple[float, float, float, float]:
    inset = APERTURE_INSET * CANVAS
    side = CANVAS - 2 * inset
    return inset, inset, side, side


# ---------------------------------------------------------------------------
# Colour → luminance (the single-tint flatten test)
# ---------------------------------------------------------------------------


def _channel_to_linear(value: int) -> float:
    c = value / 255.0
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _linear_to_channel(value: float) -> int:
    s = 12.92 * value if value <= 0.0031308 else 1.055 * value ** (1 / 2.4) - 0.055
    return max(0, min(255, round(s * 255)))


def luminance_value(hex_color: str) -> int:
    """The 0-255 grey a colour collapses to under a pure-luminance flatten. This is
    the honest stand-in for iOS's tinted/clear rendering, which keys off luminance."""
    r = int(hex_color[1:3], 16)
    g = int(hex_color[3:5], 16)
    b = int(hex_color[5:7], 16)
    y = (
        0.2126 * _channel_to_linear(r)
        + 0.7152 * _channel_to_linear(g)
        + 0.0722 * _channel_to_linear(b)
    )
    return _linear_to_channel(y)


def luminance_gray(hex_color: str) -> str:
    v = luminance_value(hex_color)
    return f"#{v:02X}{v:02X}{v:02X}"


def palette(mono: bool) -> dict[str, str]:
    base = {"sun": SUN, "ground": GROUND, "sky": SKY, "wall": WALL}
    return {k: luminance_gray(v) for k, v in base.items()} if mono else base


# ---------------------------------------------------------------------------
# SVG fragments (one per layer). Each is valid on its own for Icon Composer.
# ---------------------------------------------------------------------------


def _f(x: float) -> str:
    """Trim floats to two decimals so the committed SVG stays diff-friendly."""
    return f"{x:.2f}".rstrip("0").rstrip(".")


def _svg_doc(inner: str) -> str:
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" '
        f'viewBox="0 0 {CANVAS} {CANVAS}">\n  {inner}\n</svg>\n'
    )


def _aperture_clip_defs(clip_id: str) -> str:
    x, y, w, h = _aperture_rect()
    r = APERTURE_RADIUS * w
    return (
        f'<defs><clipPath id="{clip_id}">'
        f'<rect x="{_f(x)}" y="{_f(y)}" width="{_f(w)}" height="{_f(h)}" '
        f'rx="{_f(r)}" ry="{_f(r)}"/></clipPath></defs>'
    )


def _background_inner(pal: dict[str, str], aperture: bool) -> str:
    if not aperture:
        return f'<rect width="{CANVAS}" height="{CANVAS}" fill="{pal["sky"]}"/>'
    x, y, w, h = _aperture_rect()
    r = APERTURE_RADIUS * w
    return (
        f'<rect width="{CANVAS}" height="{CANVAS}" fill="{pal["wall"]}"/>'
        f'<rect x="{_f(x)}" y="{_f(y)}" width="{_f(w)}" height="{_f(h)}" '
        f'rx="{_f(r)}" ry="{_f(r)}" fill="{pal["sky"]}"/>'
    )


def _sun_inner(pal: dict[str, str], sagitta: float, clip_id: str | None) -> str:
    r = SUN_RADIUS * CANVAS
    cy = _sun_center_y(sagitta)
    clip = f' clip-path="url(#{clip_id})"' if clip_id else ""
    defs = _aperture_clip_defs(clip_id) if clip_id else ""
    circle = (
        f'<circle cx="{_f(CANVAS / 2)}" cy="{_f(cy)}" r="{_f(r)}" '
        f'fill="{pal["sun"]}"{clip}/>'
    )
    return defs + circle


def _ground_inner(pal: dict[str, str], sagitta: float, clip_id: str | None) -> str:
    y_edge = HORIZON_Y * CANVAS
    if sagitta > 0:
        y_peak = y_edge - sagitta * CANVAS
        # Quadratic control point placed so the curve's apex (t=0.5) lands on
        # y_peak: apex_y = y_edge + 0.5*(y_ctrl - y_edge)  =>  y_ctrl = 2*y_peak - y_edge.
        y_ctrl = 2 * y_peak - y_edge
        d = (
            f"M0,{_f(y_edge)} Q{_f(CANVAS / 2)},{_f(y_ctrl)} {CANVAS},{_f(y_edge)} "
            f"L{CANVAS},{CANVAS} L0,{CANVAS} Z"
        )
    else:
        d = f"M0,{_f(y_edge)} L{CANVAS},{_f(y_edge)} L{CANVAS},{CANVAS} L0,{CANVAS} Z"
    clip = f' clip-path="url(#{clip_id})"' if clip_id else ""
    defs = _aperture_clip_defs(clip_id) if clip_id else ""
    return defs + f'<path d="{d}" fill="{pal["ground"]}"{clip}/>'


# ---------------------------------------------------------------------------
# Variants
# ---------------------------------------------------------------------------

# key, title, has_aperture, horizon sagitta (fraction of CANVAS; 0 = straight)
VARIANTS = [
    ("A_open", "A — Open (no frame), curved horizon", False, HORIZON_SAGITTA),
    ("B_aperture", "B — Aperture, straight horizon", True, 0.0),
    ("C_curved", "C — Aperture, curved horizon", True, HORIZON_SAGITTA),
]


def variant_layers(aperture: bool, sagitta: float, mono: bool) -> list[tuple[str, str, str]]:
    """Return (suffix, description, inner-svg) for each layer, back-to-front."""
    pal = palette(mono)
    clip = "aperture" if aperture else None
    where = "cabin wall + dusk-sky aperture" if aperture else "dusk sky (full field)"
    return [
        ("bg", f"background — {where}", _background_inner(pal, aperture)),
        ("sun", "sun disc (whole; lower half occluded by ground)", _sun_inner(pal, sagitta, clip)),
        (
            "ground",
            "foreground — night ground; its top edge is the horizon",
            _ground_inner(pal, sagitta, clip),
        ),
    ]


def composite_inner(aperture: bool, sagitta: float, mono: bool) -> str:
    return "\n  ".join(inner for _, _, inner in variant_layers(aperture, sagitta, mono))


def variant_regions(aperture: bool) -> list[tuple[str, str]]:
    """The distinct filled regions a variant paints, as (name, colour). Used for the
    luminance check that the Sun is the single brightest region."""
    regions = [("sun", SUN), ("sky", SKY), ("ground", GROUND)]
    if aperture:
        regions.append(("wall", WALL))
    return regions


def luminance_ranking(aperture: bool) -> list[tuple[str, int]]:
    """Regions of a variant sorted brightest-first under a pure-luminance flatten."""
    ranked = [(name, luminance_value(hexv)) for name, hexv in variant_regions(aperture)]
    ranked.sort(key=lambda kv: kv[1], reverse=True)
    return ranked


# ---------------------------------------------------------------------------
# Preview sheet
# ---------------------------------------------------------------------------


def _tile(inner: str, size: int, masked: bool) -> str:
    radius = size * MASK_RADIUS_FRACTION if masked else 0
    svg = (
        f'<svg viewBox="0 0 {CANVAS} {CANVAS}" width="{size}" height="{size}">{inner}</svg>'
    )
    style = (
        f"width:{size}px;height:{size}px;border-radius:{radius:.1f}px;overflow:hidden;"
        "display:inline-block;line-height:0;"
    )
    return f'<div class="tile" style="{style}">{svg}</div>'


def _cell(inner: str, size: int, masked: bool, label: str) -> str:
    return f'<div class="cell">{_tile(inner, size, masked)}<div class="lbl">{label}</div></div>'


def build_preview() -> str:
    swatches = "".join(
        f'<span class="sw"><i style="background:{hexv}"></i>'
        f"{name} {hexv} &rarr; flat {luminance_value(hexv)}</span>"
        for name, hexv in [("sun", SUN), ("sky", SKY), ("ground", GROUND), ("wall", WALL)]
    )

    # Every variant at 60 pt — colour then flattened. This is the size that decides
    # it, and the flatten is where a wrong luminance order (Sun not brightest) shows.
    sixty = ""
    for _, title, ap, sag in VARIANTS:
        c = composite_inner(ap, sag, False)
        m = composite_inner(ap, sag, True)
        sixty += (
            f'<div class="c60"><div class="c60t">{title.split(",")[0]}</div>'
            f"{_tile(c, 60, True)}{_tile(m, 60, True)}"
            f'<div class="lbl">colour · flat</div></div>'
        )

    # Luminance ranking — confirm the Sun is the brightest region in every variant.
    rank_rows = ""
    for _, title, ap, sag in VARIANTS:
        ranked = luminance_ranking(ap)
        top = ranked[0][0]
        margin = ranked[0][1] - ranked[1][1]
        chips = "".join(
            f'<span class="chip{" top" if n == "sun" else ""}">{n} {v}</span>'
            for n, v in ranked
        )
        verdict = (
            f'<span class="ok">Sun brightest (+{margin})</span>'
            if top == "sun"
            else '<span class="bad">Sun NOT brightest</span>'
        )
        rank_rows += (
            f'<tr><td>{title.split(",")[0]}</td><td>{chips}</td><td>{verdict}</td></tr>'
        )

    # The chosen design: Open, curved.
    _, otitle, oap, osag = VARIANTS[0]
    ocolor = composite_inner(oap, osag, False)
    omono = composite_inner(oap, osag, True)
    color_line = "".join(_cell(ocolor, s, True, str(s)) for s in (60, 120, 180))
    mono_line = "".join(_cell(omono, s, True, str(s)) for s in (60, 120, 180))
    detail = (
        _cell(ocolor, 300, True, "1024 · masked")
        + _cell(ocolor, 300, False, "1024 · full-bleed")
        + _cell(omono, 300, True, "1024 · flattened")
    )

    # Curve-amount dial for the Open variant.
    curve_cells = ""
    for s in CURVE_CHOICES:
        flag = " · current" if abs(s - osag) < 1e-9 else ""
        label = f"{s:.3f} · {round(s * CANVAS)}px rise{flag}"
        curve_cells += _cell(composite_inner(False, s, False), 150, True, label)

    # Aperture variants, same palette, for reference.
    others = ""
    for _, title, ap, sag in VARIANTS[1:]:
        c = composite_inner(ap, sag, False)
        m = composite_inner(ap, sag, True)
        tiles = (
            _cell(c, 120, True, "120")
            + _cell(c, 60, True, "60")
            + _cell(m, 120, True, "120 · flat")
            + _cell(m, 60, True, "60 · flat")
        )
        others += f'<div class="srow"><div class="rtitle">{title}</div><div class="tiles">{tiles}</div></div>'

    generated = datetime.now(timezone.utc).isoformat(timespec="seconds")
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Sunline app icon — Open variant</title>
<style>
  :root {{ color-scheme: light dark; }}
  body {{ margin: 0; padding: 32px; font: 14px/1.5 -apple-system, system-ui, sans-serif;
         background: #ececef; color: #1c1c1e; }}
  @media (prefers-color-scheme: dark) {{ body {{ background:#1c1c1e; color:#f4f4f6; }} }}
  .wrap {{ max-width: 1180px; margin: 0 auto; }}
  h1 {{ font-size: 20px; margin: 0 0 4px; }}
  h2 {{ font-size: 13px; text-transform:uppercase; letter-spacing:.06em; opacity:.55;
        margin: 40px 0 6px; border-top: 1px solid rgba(128,128,128,.25); padding-top: 22px; }}
  h3 {{ font-size: 14px; margin: 22px 0 12px; }}
  .meta {{ opacity: .6; font-size: 12px; }}
  .note {{ font-size: 12px; opacity:.7; margin: 4px 0 14px; }}
  .legend {{ margin: 14px 0 4px; display:flex; flex-wrap:wrap; gap:16px; }}
  .sw {{ display:inline-flex; align-items:center; gap:7px; font-size:12px; opacity:.85; }}
  .sw i {{ width:16px; height:16px; border-radius:4px; box-shadow: inset 0 0 0 1px rgba(128,128,128,.4); }}
  .srow {{ padding: 18px 0; border-bottom: 1px solid rgba(128,128,128,.15); }}
  .rtitle {{ font-size: 14px; font-weight: 600; margin-bottom: 14px; }}
  .pair {{ display:flex; flex-direction:column; gap:22px; }}
  .gh {{ font-size:10px; text-transform:uppercase; letter-spacing:.05em; opacity:.45; margin-bottom:10px; }}
  .tiles {{ display:flex; align-items:flex-end; gap:18px; flex-wrap:wrap; }}
  .cell {{ display:flex; flex-direction:column; align-items:center; gap:7px; }}
  .lbl {{ font-size:10px; opacity:.5; }}
  .tile {{ box-shadow: 0 1px 4px rgba(0,0,0,.18), inset 0 0 0 0.5px rgba(0,0,0,.06); }}
  .dblock {{ margin-top: 6px; }}
  .sixtyrow {{ display:flex; gap:32px; flex-wrap:wrap; }}
  .c60 {{ display:flex; flex-direction:column; align-items:center; gap:6px; }}
  .c60 .tile {{ margin: 0 3px; }}
  .c60 > .tile {{ display:inline-block; }}
  .c60t {{ font-size:12px; font-weight:600; }}
  .c60 {{ }}
  .rank {{ border-collapse:collapse; font-size:12px; margin-top:6px; }}
  .rank td {{ padding:7px 14px 7px 0; vertical-align:middle; border-bottom:1px solid rgba(128,128,128,.15); }}
  .chip {{ display:inline-block; padding:2px 7px; margin:0 4px 0 0; border-radius:5px;
           background:rgba(128,128,128,.16); font-variant-numeric:tabular-nums; }}
  .chip.top {{ background:#f5a321; color:#1a1200; font-weight:700; }}
  .ok {{ color:#1f9d55; font-weight:600; }}
  .bad {{ color:#d23; font-weight:700; }}
</style></head>
<body>
  <div class="wrap">
    <h1>Sunline app icon — Open (no frame)</h1>
    <div class="meta">Generated {generated} · tools/app_icon.py · dusk sky, amber Sun brightest, curved horizon</div>
    <div class="legend">{swatches}</div>
    <p class="note">Icons are shown behind an approximate iOS corner mask. "Flattened" is the
      luminance collapse — the honest stand-in for iOS 26's tinted / clear rendering, which
      discards colour. The Sun must be the brightest region there or it vanishes when tinted.</p>

    <h2>Every variant at 60&nbsp;pt — the size that decides it</h2>
    <div class="sixtyrow">{sixty}</div>

    <h2>Luminance check — is the Sun the brightest region?</h2>
    <p class="note">Each region's flattened value (0&nbsp;black … 255&nbsp;white), brightest first.
      The Sun must top the list by a wide margin for the tinted / clear exports to read.</p>
    <table class="rank">{rank_rows}</table>

    <h2>The pick — Open, curved horizon</h2>
    <div class="srow"><div class="pair">
      <div class="grp"><div class="gh">Colour · 60 / 120 / 180&nbsp;pt</div><div class="tiles">{color_line}</div></div>
      <div class="grp"><div class="gh">Flattened to one tint</div><div class="tiles">{mono_line}</div></div>
    </div></div>
    <div class="dblock"><h3>1024&nbsp;pt detail</h3><div class="tiles">{detail}</div></div>

    <h2>Curve amount — how slight?</h2>
    <p class="note">The Open horizon at several sagitta values (how far the arc's centre rises
      above its edges). Set <code>HORIZON_SAGITTA</code> to the one you like.</p>
    <div class="tiles">{curve_cells}</div>

    <h2>Aperture framings (same palette, for reference)</h2>
    {others}
  </div>
</body></html>
"""


# ---------------------------------------------------------------------------
# README (layer inventory), regenerated so it never drifts from the SVGs.
# ---------------------------------------------------------------------------


def build_readme(filenames: dict[str, list[str]]) -> str:
    lines = [
        "# App-icon artwork",
        "",
        "Generated by `tools/app_icon.py` — do not edit by hand; re-run the script.",
        "",
        "The chosen framing is **A — Open**, with a shallow curved horizon. B and C",
        "(aperture framings) are kept for reference.",
        "",
        "Each variant is emitted as separate SVG layers for Icon Composer. Stack them",
        "**back-to-front in the order listed** (background at the bottom). The Sun sits",
        "*between* background and ground on purpose: the ground layer's top edge is the",
        "horizon, and drawing it last is what submerges the Sun's lower half.",
        "",
        "Icon Composer applies its own rounded mask, so backgrounds are full-bleed",
        "1024x1024 squares and all meaningful content stays inside the central ~80%.",
        "",
    ]
    for _, title, aperture, sagitta in VARIANTS:
        lines.append(f"## {title}")
        lines.append("")
        for (_, desc, _), fname in zip(
            variant_layers(aperture, sagitta, False), filenames[title]
        ):
            lines.append(f"- `{fname}` — {desc}")
        lines.append("")
    lines.append("`preview.html` is the judging sheet (open in a browser).")
    lines.append("")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Driver
# ---------------------------------------------------------------------------


def output_dir(override: str | None) -> str:
    if override:
        return os.path.abspath(override)
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(here, "app_icon")


def icon_assets_dir() -> str:
    """The shipped Icon Composer bundle's Assets/ folder. The generator refreshes
    the chosen (Open) layers here so the app icon stays in lockstep with the SVG
    sources; icon.json (positions, glass, appearance fills) is hand-tuned and left
    untouched."""
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(
        os.path.join(here, "..", "Sunline", "AppIcon.icon", "Assets")
    )


def print_luminance_check() -> bool:
    """Print the per-variant luminance ranking and return True iff the Sun is the
    brightest region in every variant (what the tinted/clear exports require)."""
    print("luminance check (flattened 0-255; Sun must be brightest):")
    ok = True
    for _, title, aperture, _sag in VARIANTS:
        ranked = luminance_ranking(aperture)
        top, top_v = ranked[0]
        margin = top_v - ranked[1][1]
        ranking = ", ".join(f"{n} {v}" for n, v in ranked)
        good = top == "sun"
        ok = ok and good
        print(f"  {title.split(',')[0]:<28} {ranking}  -> {'OK +' + str(margin) if good else 'FAIL'}")
    return ok


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--outdir",
        default=None,
        help="Directory for the SVG layers and preview (default: tools/app_icon/).",
    )
    args = parser.parse_args()

    out = output_dir(args.outdir)
    os.makedirs(out, exist_ok=True)

    written: list[str] = []
    filenames: dict[str, list[str]] = {}
    for key, title, aperture, sagitta in VARIANTS:
        names: list[str] = []
        for suffix, _, inner in variant_layers(aperture, sagitta, False):
            fname = f"{key}_{suffix}.svg"
            with open(os.path.join(out, fname), "w") as f:
                f.write(_svg_doc(inner))
            written.append(fname)
            names.append(fname)
        filenames[title] = names

    with open(os.path.join(out, "preview.html"), "w") as f:
        f.write(build_preview())
    written.append("preview.html")

    with open(os.path.join(out, "README.md"), "w") as f:
        f.write(build_readme(filenames))
    written.append("README.md")

    print(f"wrote {len(written)} files to {out}")
    for name in written:
        print(f"  {name}")

    # Keep the shipped .icon's artwork in sync with the chosen (Open) layers.
    assets = icon_assets_dir()
    if os.path.isdir(assets):
        for suffix in ("bg", "sun", "ground"):
            fname = f"A_open_{suffix}.svg"
            shutil.copyfile(os.path.join(out, fname), os.path.join(assets, fname))
        print(f"\nsynced Open layers into {assets}")
    else:
        print(f"\n(skipped icon sync — {assets} not present yet)")

    print()
    ok = print_luminance_check()

    print("\nopen the judging sheet:")
    print(f"  {os.path.join(out, 'preview.html')}")
    if not ok:
        raise SystemExit("luminance check failed: the Sun is not the brightest region")


if __name__ == "__main__":
    main()
