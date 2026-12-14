#!/usr/bin/env python3
"""Draws the DMG window background into assets/dmg-background.tiff.

The page is captured with headless Chrome at 1x and 2x, and the two PNGs are combined into one
HiDPI TIFF so Finder picks the sharp one on Retina screens. The layout matches the icon positions
in Packaging/dmg_settings.py: Headroom.app at (170, 210) and Applications at (470, 210), 128 pt icons,
with each icon and its Finder label sitting in a soft well.

Run with `make dmg-background` (needs Google Chrome). The TIFF is committed, so `make dmg` doesn't.
"""
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from media import ROOT, draw, need_chrome, quietly, run

OUT = ROOT / "assets/dmg-background.tiff"

CSS = """
* { box-sizing: border-box; margin: 0; padding: 0; }
body { position: relative; overflow: hidden; color: #1D1E23;
  font-family: -apple-system, "SF Pro Text", system-ui, sans-serif; -webkit-font-smoothing: antialiased;
  background: radial-gradient(90% 70% at 50% 0%, #FFFFFF 0%, rgba(255,255,255,0) 70%), linear-gradient(180deg, #F6F6F8, #EBEBEF); }
.brand { position: absolute; top: 34px; left: 0; right: 0; display: flex; justify-content: center; align-items: center; gap: 9px;
  font: 600 15px/1 -apple-system, "SF Pro Display", system-ui; letter-spacing: -.01em; }
.brand svg { width: 22px; height: 22px; border-radius: 6px; box-shadow: 0 1px 3px rgba(0,0,0,.18); }
.well { position: absolute; top: 124px; width: 176px; height: 196px; border-radius: 36px;
  background: linear-gradient(180deg, rgba(255,255,255,.75), rgba(255,255,255,.35));
  box-shadow: inset 0 0 0 1px rgba(20,22,30,.06), 0 1px 2px rgba(20,22,30,.04), 0 10px 30px rgba(20,22,30,.05); }
.arrow { position: absolute; left: 0; top: 200px; }
.hint { position: absolute; bottom: 38px; left: 0; right: 0; text-align: center; font-size: 12.5px; color: #7C7F88; }
.hint b { font-weight: 600; color: #1D1E23; }"""


def page():
    # Between the two icons, meter cells filling up toward Applications.
    cells = "".join(f'<rect x="{262 + i * 22}" y="-4" width="14" height="8" rx="3.4" fill="#4A8EFF" opacity="{opacity}"/>'
                    for i, opacity in enumerate((.16, .3, .5, .75, 1)))
    return f"""<div class="brand">{(ROOT / "assets/icon.svg").read_text()}Headroom</div>
<div class="well" style="left:82px"></div><div class="well" style="left:382px"></div>
<svg class="arrow" width="640" height="20" viewBox="0 -10 640 20">{cells}<path d="M374 -8 L382 0 L374 8" fill="none" stroke="#4A8EFF"
  stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/></svg>
<div class="hint">Drag <b>Headroom</b> onto <b>Applications</b> to install</div>"""


def main():
    need_chrome("draw the DMG background")
    with tempfile.TemporaryDirectory() as tmp:
        one, two = Path(tmp) / "background.png", Path(tmp) / "background@2x.png"
        for scale, out in ((1, one), (2, two)):
            draw(page(), (640, 400), out, CSS, scale)
        # Mark the 2x image as 144 dpi so tiffutil pairs it with the 72 dpi one.
        quietly("sips", "-s", "dpiWidth", 144, "-s", "dpiHeight", 144, two)
        run("tiffutil", "-cathidpicheck", one, two, "-out", OUT)
    print(OUT.relative_to(ROOT))


if __name__ == "__main__":
    main()
