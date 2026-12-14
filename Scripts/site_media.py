#!/usr/bin/env python3
"""Builds the marketing site's images in site/public/ from the app's own fixture renders.

1. `HeadroomApp --render all` draws every UI state offscreen with demo data (never live data).
2. The dark renders the page uses are converted to WebP as they are, under site/public/img/.
3. The first Mac App Store screenshot in appstore/screenshots/2880x1800/ (run `make appstore`
   first) is cut down to og.jpg, the link preview.
4. `HeadroomWidgetPreview --mobile` draws the iPhone and Watch run screens for img/widgets/.
5. The screens the page shows inside its device frames go to img/dev/: iPhone, iPad and Watch
   screenshots from appstore/mobile/1-normal/ (made by `make mobile-appstore`), and the iPhone
   Limits card in each pacing state, set under a real screenshot's status and navigation bars.

The other images in img/widgets/ (desktop widgets, Lock Screen, complications, the session Live
Activity) are hand-cropped from `HeadroomWidgetPreview` and aren't rebuilt here.

Run with `make site-media` (needs cwebp and ImageMagick: brew install webp imagemagick).
"""
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from media import ROOT, fixture_renders, need, render, run

PUBLIC = ROOT / "site/public"
STORE = ROOT / "appstore/screenshots/2880x1800"
SHOTS = ROOT / "appstore/mobile/1-normal"

# Each table maps a site image (the page loads /img/<name>.webp) to the render it comes from.
RENDERS = {
    **{name: f"{name}-dark" for name in ("pace-mockup", "pace-plenty", "pace-onpace", "pace-tight", "pace-verytight",
                                         "activity-all-7d", "settings-2", "onboarding-3")},
    "share-card-claude": "share-card-claude",
    # Agent runs: the list as it leads (a question, your turn, the day's receipt), and a run's page
    # in the states the page walks through.
    "runs-needs-you": "runs-mixed-dark", "runs-your-turn": "runs-your-turn-dark", "runs-day": "runs-settled-dark",
    "runpage-question": "runpage-input-1-briefing-dark", "runpage-briefing": "runpage-mixed-4-briefing-dark",
    "runpage-lanes": "runpage-timeline-1-lanes-dark", "runpage-limit": "runpage-limit-1-briefing-dark",
    "runpage-finished": "runpage-finished-1-briefing-dark",
}
# Cut from a render: the part to keep and the height it fills at 768 wide. The 5-hour sessions tile shows the
# Limits chart's session lane, from the legend to the stat row; the 5-hour section's states show the Limits card
# from its top, below the popover's header, and the page fades its foot out.
CROPS = {
    "sessions": ("pace-limits-session-dark", "768x642+0+398", 660),
    **{f"limits-{s}": (f"pace-limits-{s}-dark", "768x1150+0+96", 1150) for s in ("session", "runsout", "amber", "blocked", "daily")},
}
# Menu bar items, drawn on a transparent background.
STATUS_ITEMS = ["default", "percent", "session", "tighter", "urgent", "runs-one", "runs-several", "runs-input", "runs-quiet"]
# iPhone and Watch run screens: the preview, and the part of it to keep.
MOBILE = {
    "iphone-runs": ("mobile-runs-names-fill-dark", []),
    "watch-run": ("mobile-watch-runpage-names-0", []),
    "live-activity-run": ("mobile-liveactivity-runs-names", ["-crop", "736x300+48+46", "+repage"]),
}
# Screens for the page's device frames: the App Store folder, the width to scale to, and the screenshots.
DEVICE_SHOTS = {
    "iphone": ("iphone-dynamic-island-medium-1206x2622", 603,
               {"now": "01-now", "session": "03-session", "burn": "04-burn", "activity": "06-activity", "light": "10-light"}),
    "ipad": ("ipad-13-inch-2752x2064", 1376, {"now": "01-now", "activity": "06-activity", "light": "10-light"}),
    "watch": ("watch-ultra-4-422x514", 422,
              {"plenty": "06-plenty", "ontrack": "08-on-pace", "tight": "05-week", "verytight": "07-tight",
               "session": "01-session", "warning": "02-warning", "paused": "03-paused", "sessions": "09-sessions"}),
}
# The iPhone Limits card in each pacing state, and the screenshot whose status and navigation bars sit
# above it, which names the same tool.
IPHONE_STATES = {"plenty": "03-session", "ontrack": "02-pace", "tight": "03-session", "verytight": "02-pace"}


def main():
    need("cwebp", "magick", purpose=" for the site images", brew="webp imagemagick")
    slides = sorted(STORE.glob("*.png"))
    if not slides:
        sys.exit("Run `make appstore` first: the link preview is cut from its first screenshot.")
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        raw, mobile = fixture_renders(tmp / "raw"), tmp / "mobile"
        render("HeadroomWidgetPreview", mobile, "--mobile")
        print("Writing site/public/")

        def webp(name, src, quality, edit=[]):
            """Converts an image for the page, after ImageMagick's edits to it if there are any."""
            out = PUBLIC / "img" / f"{name}.webp"
            out.parent.mkdir(exist_ok=True)
            if edit:
                cut = tmp / f"{out.stem}.png"
                run("magick", *([src] if src else []), *edit, cut)
                src = cut
            run("cwebp", "-quiet", "-q", quality, "-alpha_q", 100, "-m", 6, src, "-o", out)
            print(f"  {out.relative_to(ROOT)}")

        for name, source in RENDERS.items():
            webp(name, raw / f"{source}.png", 86)
        for name, (source, part, height) in CROPS.items():
            webp(name, raw / f"{source}.png", 86, ["-crop", part, "+repage", "-filter", "Lanczos", "-resize", f"768x{height}^",
                                                   "-gravity", "center", "-crop", f"768x{height}+0+0", "+repage"])
        for item in STATUS_ITEMS:
            webp(f"statusitem-{item}", raw / f"statusitem-{item}-dark.png", 90)
        for name, (preview, crop) in MOBILE.items():
            webp(f"widgets/{name}", mobile / f"{preview}.png", 90, crop)

        for device, (folder, width, shots) in DEVICE_SHOTS.items():
            for name, shot in shots.items():
                src = SHOTS / folder / f"{shot}.png"
                if not src.exists():
                    sys.exit(f"{src.relative_to(ROOT)} is missing: run `make mobile-appstore` first.")
                webp(f"dev/{device}-{name}", src, 84, ["-filter", "Lanczos", "-resize", f"{width}x"])
        # A screenshot is 1206 px wide with its card 1112 px wide at (47, 396); the render's card is
        # 716 px wide inside a 32 px margin. The page color fills the rest of the screen.
        for name, bars in IPHONE_STATES.items():
            webp(f"dev/iphone-{name}", None, 84, [
                "-size", "1206x2622", "xc:rgb(20,22,25)",
                "(", SHOTS / DEVICE_SHOTS["iphone"][0] / f"{bars}.png", "-crop", "1206x380+0+0", "+repage", ")", "-geometry", "+0+0", "-composite",
                "(", mobile / f"mobile-screen-limits-{name}-dark.png", "-shave", "32x32", "-filter", "Lanczos", "-resize", "1112x", ")",
                "-geometry", "+47+396", "-composite", "-filter", "Lanczos", "-resize", "603x"])

        # The link preview: the hero slide, cut to 1200 x 630 around its headline and popover.
        run("magick", slides[0], "-resize", "1200x750", "-crop", "1200x630+0+44", "+repage", "-quality", 84, PUBLIC / "og.jpg")
        print("  site/public/og.jpg")


if __name__ == "__main__":
    main()
