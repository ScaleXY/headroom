#!/usr/bin/env python3
"""Builds the Mac App Store assets in appstore/ from the app's own fixture renders.

1. `HeadroomApp --render all` draws every UI state offscreen with demo data (never live data).
2. Each screenshot is laid out once as a 1440-pt-wide HTML page.
3. Headless Chrome captures it twice:
   - screenshots/2880x1800/  16:10 at 2x, the size App Store Connect accepts for Mac screenshots;
   - screenshots/1920x1080/  16:9 at 1.333x, the 1080p set (also the frames of the app preview).
4. ffmpeg joins the 1080p frames into preview/headroom-preview-1920x1080.mp4 (H.264, 30 fps, silent AAC).
5. icon/headroom-icon-1024.png is rendered from assets/icon.svg.

Run with `make appstore` (needs Google Chrome and ffmpeg; rsvg-convert, ImageMagick and pngquant are optional).
"""
import html
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from media import BASE_CSS, ROOT, STATE, draw, fixture_renders, label, need, need_chrome, png_size, quietly, run, shot

OUT = ROOT / "appstore"
W = 1440
SIZES = [("2880x1800", 900, 2), ("1920x1080", 810, 4 / 3)]
CODEX = "#10A37F"
CARD = 384                  # a popover's width
LABEL = 34                  # a label and the space under it
WINDOW = "border-radius:14px;filter:none;box-shadow:0 0 0 1px rgba(255,255,255,.06),0 30px 70px rgba(0,0,0,.55)"


def wall(base, *glows):
    """A desktop wallpaper: a dark base with glows in the brand and pacing colors."""
    return ",".join([f"radial-gradient({g}, transparent 70%)" for g in glows] + [f"linear-gradient({base})"])


WALLS = {
    "hero": wall("160deg, #141833, #0C0E18 60%, #0A1A24", "55% 75% at 92% 8%, rgba(74,142,255,.45)",
                 "50% 70% at 0% 100%, rgba(217,119,87,.38)", "45% 60% at 60% 115%, rgba(16,163,127,.32)"),
    "blue": wall("180deg, #10142A, #0B0C14", "60% 80% at 50% -10%, rgba(74,142,255,.34)", "40% 50% at 100% 100%, rgba(106,168,255,.16)"),
    "amber": wall("170deg, #1A1510, #0D0C10 55%, #130C12", "50% 70% at 0% 0%, rgba(255,194,72,.26)",
                  "45% 60% at 100% 100%, rgba(255,105,130,.22)"),
    "violet": wall("160deg, #15122B, #0C0C16", "55% 75% at 100% 0%, rgba(140,110,255,.30)", "50% 70% at 0% 100%, rgba(74,142,255,.22)"),
    "green": wall("160deg, #0E1A18, #0B0D10 60%", "55% 70% at 100% 10%, rgba(16,163,127,.30)", "50% 70% at 0% 100%, rgba(217,119,87,.26)"),
    "light": wall("160deg, #E6ECF8, #F3EEF2 60%, #E4F0EC", "60% 70% at 92% 10%, rgba(100,168,255,.50)",
                  "55% 65% at 0% 100%, rgba(240,160,132,.50)", "50% 60% at 55% 115%, rgba(63,208,163,.38)"),
}

CSS = BASE_CSS + """
.slide { position: relative; width: 1440px; overflow: hidden; --eyebrow: rgba(244,244,246,.56); --sub: rgba(244,244,246,.66); }
.slide.light { --title: #16171B; --eyebrow: rgba(22,23,27,.5); --sub: rgba(22,23,27,.64); }     /* dark copy on the light wallpaper */
.copy { position: absolute; left: 100px; top: 50%; transform: translateY(-50%); width: 500px; }
.copy.top { left: 0; right: 0; top: var(--top); transform: none; width: auto; text-align: center; }
.copy p { margin-top: 18px; font: 400 21px/1.45 -apple-system, system-ui; color: var(--sub); max-width: 460px; }
.copy.top p { margin-inline: auto; max-width: 860px; }
.eyebrow { display: inline-flex; align-items: center; gap: 10px; font: 600 14px/1 ui-monospace, "SF Mono", Menlo, monospace;
  letter-spacing: .16em; text-transform: uppercase; color: var(--eyebrow); }
h1 { margin-top: 20px; font: 800 60px/1.02 -apple-system, "SF Pro Display", system-ui; letter-spacing: -.035em; color: var(--title); }
i { --glow: 12px; }
.fit { position: absolute; transform-origin: 0 0; }
.label { gap: 9px; height: 20px; margin: 0 4px 14px; letter-spacing: .12em; color: rgba(244,244,246,.6); }
.cards { display: grid; grid-auto-flow: column; grid-auto-columns: 384px; align-items: start; }
.shot { border-radius: 26px; filter: drop-shadow(0 30px 60px rgba(0,0,0,.55)); }
.pile { position: relative; height: 100%; } .pile > * { position: absolute; }
.menubar { position: absolute; inset: 0 0 auto 0; height: 34px; display: flex; align-items: center; justify-content: flex-end;
  gap: 20px; padding: 0 22px; background: rgba(8,9,16,.42); backdrop-filter: blur(20px); }
.menubar img { height: 24px; }
span { font: 500 14px -apple-system, system-ui; opacity: .92; font-variant-numeric: tabular-nums; }
.strip { height: 58px; margin-bottom: 26px; border-radius: 16px; overflow: hidden; display: flex; align-items: center; justify-content: flex-end;
  gap: 24px; padding: 0 24px; box-shadow: 0 0 0 1px rgba(255,255,255,.08), 0 16px 36px rgba(0,0,0,.4);
  background: linear-gradient(rgba(8,8,16,.34), rgba(8,8,16,.34)), linear-gradient(115deg, #1A2150, #3B2A5C 55%, #0F2F45); }
.strip img { height: 33px; }
.strip span { font-size: 18px; opacity: 1; }
"""


class Slide:
    """One screenshot: a wallpaper, a copy block and a visual scaled to fit the space left."""

    def __init__(self, name, wall, eyebrow, title, sub, visual, size=None, side=False, accent=None):
        self.name, self.wall, self.visual, self.size, self.side = name, wall, visual, size, side
        dot = f'<i style="--c:{accent}"></i>' if accent else ""
        self.copy = f'<div class="eyebrow">{dot}{html.escape(eyebrow)}</div><h1>{title}</h1><p>{html.escape(sub)}</p>'

    def page(self, h):
        top = round(h * .075)
        if self.size:
            x, y, bw, bh = (630, 70, W - 630 - 70, h - 140) if self.side else (80, top + 205, W - 160, h - top - 205 - 44)
            vw, vh = self.size
            s = min(bw / vw, bh / vh, 1.0)
            visual = (f'<div class="fit" style="left:{x + (bw - vw * s) / 2:.1f}px;top:{y + (bh - vh * s) / 2:.1f}px;'
                      f'width:{vw}px;height:{vh}px;transform:scale({s:.4f})">{self.visual}</div>')
        else:
            visual = self.visual(h)
        return (f'<div class="slide {self.wall}" style="--top:{top}px;height:{h}px;background:{WALLS[self.wall]}">'
                f'<div class="copy{"" if self.side else " top"}">{self.copy}</div>{visual}</div>')


def slides(raw):
    def cards(cells, height=760, gap=40, **crop):
        """Labelled popovers side by side, and their size: (label, render, dot color, its own crop)."""
        drawn = "".join(f"<div>{label(text, color)}{shot(f'{raw}/{render}.png', height, **crop, **dict(*own))}</div>"
                        for text, render, color, *own in cells)
        return dict(visual=f'<div class="cards" style="gap:{gap}px">{drawn}</div>', size=(len(cells) * (CARD + gap) - gap, height + LABEL))

    def pile(size, *layers):
        """Pieces placed over each other: (position, piece)."""
        return dict(visual='<div class="pile">' + "".join(f'<div style="{at}">{piece}</div>' for at, piece in layers) + "</div>", size=size)

    def popover(h, scale=1.22):
        # Hangs from the menu bar under the status item and runs off the bottom edge.
        return (f'<div class="menubar"><img src="{raw}/statusitem-dark.png"><span>Tue 10:02</span></div>'
                f'<div class="fit" style="right:150px;top:44px;width:{CARD}px;transform-origin:100% 0;transform:scale({scale})">'
                f'{shot(f"{raw}/pace-mockup-dark.png", round((h - 44) / scale) + 40, fade=90)}</div>')

    options = [("Default", "default"), ("With percentages", "percent"), ("Tracks the 5-hour session", "session"),
               ("Whichever is tighter", "tighter"), ("Most urgent only", "urgent")]
    strips = "".join(f'{label(t)}<div class="strip"><img src="{raw}/statusitem-{o}-dark.png"><span>Tue 10:02</span></div>' for t, o in options)

    # The runs' cards keep their own heights; one taller than the limit is cut there with a fade.
    limit = 560
    runs = [("Runs · needs you first", "runs-mixed-dark", STATE["verytight"]),
            ("A page for each run", "runpage-timeline-1-lanes-dark", STATE["plenty"]),
            ("Questions come first", "runpage-input-1-briefing-dark", STATE["verytight"])]
    tall = {render: png_size(raw / f"{render}.png")[1] / 2 for _, render, _ in runs}
    runs = cards([(*run, {} if tall[run[1]] > limit else dict(height=None)) for run in runs], height=limit, fade=82)
    runs["size"] = runs["size"][0], round(min(limit, max(tall.values())) + LABEL)

    return [
        Slide("01-hero", "hero", "Headroom for Claude & Codex", "Will this week's<br>allowance last?",
              "See what's left of your Claude and Codex plans against the time left until they renew, right in your menu bar.",
              popover, side=True, accent=STATE["plenty"]),
        Slide("02-pace", "blue", "Not just a percentage", "Use more, keep going, or ease off.",
              "82% left means little if it renews tomorrow. Headroom weighs what's left against the time left.",
              **cards([("Plenty", "pace-plenty-dark", STATE["plenty"]), ("On track", "pace-onpace-dark", STATE["onpace"]),
                       ("Getting tight", "pace-tight-projection-dark", STATE["tight"]), ("Very tight", "pace-verytight-dark", STATE["verytight"])], gap=36),
              accent=STATE["onpace"]),
        # The Limits card draws the session under the week. These renders differ in height (a banner adds a row),
        # so each keeps its own scale.
        Slide("03-session", "amber", "5-hour sessions", "The limit you hit first, front and center.",
              "Every session as a bar under the week, a heads-up before it runs out, and exactly when you're back.",
              **cards([("Every session, under the week", "pace-limits-session-dark", STATE["onpace"]),
                       ("Runs out early", "pace-limits-runsout-dark", STATE["tight"]), ("75% · amber", "pace-limits-amber-dark", STATE["tight"]),
                       ("Paused until reset", "pace-limits-blocked-dark", STATE["verytight"])], gap=36, position=None), accent=STATE["tight"]),
        Slide("04-menubar", "violet", "Your week at a glance", "Five cells.<br>One look.",
              "Blue means room to spare, white means on track, amber and rose mean slow down. An hourglass flags allowance about to renew unused.",
              strips, (640, len(options) * 118 - 26), side=True, accent=STATE["plenty"]),
        Slide("05-welcome", "hero", "Welcome", "Set up in<br>a minute.",
              "Pick your tools, shape the menu bar and tune the warnings, with a live preview at every step.",
              **pile((880, 700), ("right:0;top:0;width:640px;opacity:.9", shot(f"{raw}/onboarding-2-light.png", style=WINDOW)),
                     ("left:0;bottom:0;width:800px", shot(f"{raw}/onboarding-3-dark.png", style=WINDOW))), side=True),
        Slide("06-activity", "green", "Activity", "See where the tokens go.",
              "Tokens and cost by hour and by model, and how every past week went.",
              **cards([("Tokens and cost · 24 hours", "activity-all-24h-dark", None),
                       ("Past weeks · 5-hour sessions", "activity-all-7d-dark", None, dict(position="bottom"))], fade=88), accent=CODEX),
        Slide("07-settings", "blue", "Settings", "Every change, previewed live.",
              "Turn meters and graphs on or off, set the 5-hour warning, and see the card or alert before you leave.",
              shot(f"{raw}/settings-3-dark.png", style=WINDOW), (968, 640)),
        Slide("08-appearance", "light", "Light or dark", "Looks at home on any desktop.",
              "Follows your system appearance, or pick light or dark yourself.",
              **pile((820, 1100), *((f"width:{CARD}px;{at}", shot(f"{raw}/pace-mockup-{theme}.png", 1040, fade=86))
                                    for at, theme in (("left:0;top:0", "light"), ("right:0;top:60px", "dark")))), side=True),
        Slide("09-callouts", "amber", "No surprises", "Caps, early resets and expiring credits, flagged.",
              "Know when one model's cap is the one to watch, and use reset credits before they lapse.",
              **cards([("Model cap reached", "pace-cap-empty-dark", STATE["verytight"]), ("Early reset", "pace-early-reset-dark", STATE["plenty"]),
                       ("Reset credits expiring", "pace-credits-dark", STATE["tight"])], height=560, position="bottom"), accent=STATE["verytight"]),
        Slide("10-runs", "violet", "Agent runs", "Know which run needs you.",
              "Follow every Claude Code and Codex run: how far along it is, what it's asking, and whether it reaches the 5-hour limit before it finishes.",
              **runs, accent=STATE["verytight"]),
    ]


def icon(out):
    svg = ROOT / "assets/icon.svg"
    if shutil.which("rsvg-convert") and shutil.which("magick"):
        with tempfile.TemporaryDirectory() as tmp:
            art = Path(tmp) / "art.png"
            run("rsvg-convert", "-w", 824, "-h", 824, svg, "-o", art)
            run("magick", "-size", "1024x1024", "xc:none", "(", art, "-background", "rgba(0,0,0,0.35)", "-shadow", "100x14+0+10", ")",
                "-gravity", "center", "-geometry", "+0+6", "-composite", art, "-gravity", "center", "-composite", out)
    else:
        quietly("sips", "-s", "format", "png", "-z", 1024, 1024, svg, "--out", out)


def preview(frames, out, hold=3.4, fade=0.5):
    """A crossfaded slideshow of the 1080p screenshots: H.264 High, 30 fps, with the stereo audio track previews need."""
    inputs, graph, last = [], [], "[0:v]"
    for i, frame in enumerate(frames):
        inputs += ["-loop", 1, "-t", hold, "-framerate", 30, "-i", frame]
        if i:
            graph.append(f"{last}[{i}:v]xfade=transition=fade:duration={fade}:offset={i * (hold - fade):.2f}[x{i}]")
            last = f"[x{i}]"
    graph.append(f"{last}format=yuv420p[v]")
    total = len(frames) * (hold - fade) + fade
    run("ffmpeg", "-y", "-loglevel", "error", *inputs, "-f", "lavfi", "-t", f"{total:.2f}",
        "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-filter_complex", ";".join(graph),
        "-map", "[v]", "-map", f"{len(frames)}:a", "-c:v", "libx264", "-profile:v", "high", "-level", "4.0", "-preset", "slow",
        "-b:v", "10M", "-maxrate", "12M", "-bufsize", "24M", "-r", 30, "-c:a", "aac", "-b:a", "256k",
        "-movflags", "+faststart", "-t", f"{total:.2f}", out)
    return total


def main():
    need_chrome("capture the App Store screenshots")
    need("ffmpeg", purpose=" for the app preview", brew="ffmpeg")
    with tempfile.TemporaryDirectory() as tmp:
        pages = slides(fixture_renders(Path(tmp) / "raw"))
        print("Writing appstore/")
        for sub in ("screenshots", "preview", "icon"):
            shutil.rmtree(OUT / sub, ignore_errors=True)
            (OUT / sub).mkdir(parents=True)
        for size, h, scale in SIZES:
            (OUT / "screenshots" / size).mkdir()
            for slide in pages:
                out = OUT / "screenshots" / size / f"{slide.name}.png"
                draw(slide.page(h), (W, h), out, CSS, scale)
                # App Store Connect rejects screenshots with an alpha channel; flatten to opaque RGB.
                flat = Path(tmp) / "flat.jpg"
                quietly("sips", "-s", "format", "jpeg", out, "--out", flat)
                quietly("sips", "-s", "format", "png", flat, "--out", out)
                print(f"  {out.relative_to(ROOT)}")
    video = OUT / "preview/headroom-preview-1920x1080.mp4"
    seconds = preview(sorted((OUT / "screenshots/1920x1080").glob("*.png")), video)
    print(f"  {video.relative_to(ROOT)} ({seconds:.1f} s)")
    icon(OUT / "icon/headroom-icon-1024.png")
    print("  appstore/icon/headroom-icon-1024.png")


if __name__ == "__main__":
    main()
