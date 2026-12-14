#!/usr/bin/env python3
"""Builds the README images in media/ from the app's own fixture renders.

1. `HeadroomApp --render all` draws every UI state offscreen (no live data).
2. Each README image is laid out as a small HTML page around those renders.
3. Headless Chrome captures each page at 2x; pngquant shrinks the result when available.

Run with `make screenshots` (needs Google Chrome; pngquant is optional).
"""
import html
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from media import BASE_CSS, INK, ROOT, STATE, draw, fixture_renders, label, need_chrome, png_size, shot

MEDIA = ROOT / "media"
WIDTH, PADDING, GAP = 960, 34, 26       # a panel, and its grid's column gap
INNER = WIDTH - 2 * PADDING
CARD = "border-radius:18px;box-shadow:0 0 0 1px rgba(255,255,255,.08),0 20px 40px rgba(0,0,0,.4)"
WINDOW = "border-radius:12px;box-shadow:0 14px 34px rgba(0,0,0,.45);"

CSS = BASE_CSS + """
.panel { border-radius: 28px; padding: 34px 34px 38px;
  background: radial-gradient(120% 60% at 50% 0%, rgba(255,255,255,.06), rgba(255,255,255,0) 60%), linear-gradient(180deg, #17181D, #0F1014);
  box-shadow: inset 0 0 0 1px rgba(255,255,255,.07), inset 0 1px 0 rgba(255,255,255,.08); }
.label { --glow: 10px; gap: 8px; height: 18px; margin: 0 4px 12px; font-size: 10.5px; letter-spacing: .14em; color: #8A8D96; }
i { width: 7px; height: 7px; }
.shot { border-radius: 22px; }
.grid { display: grid; gap: 30px 26px; align-items: start; }
.mb { height: 30px; width: 100%; display: flex; align-items: center; justify-content: flex-end; gap: 18px; padding: 0 18px;
  font: 500 13px -apple-system, system-ui; font-variant-numeric: tabular-nums; }
.mb img { height: 22px; }
.opt { display: grid; grid-template-columns: 300px 1fr; align-items: center; gap: 20px; margin-bottom: 14px; font: 600 15px -apple-system, system-ui; }
.opt > span { padding-left: 4px; }
.opt .wall { height: 50px; border-radius: 12px; display: flex; align-items: center; }
.opt .mb { padding: 0 16px; }
"""

HERO_CSS = """
.hero { position: relative; width: 960px; height: 600px; border-radius: 30px; overflow: hidden; background: var(--wall);
  box-shadow: inset 0 0 0 1px var(--edge); color: var(--ink); }
.hero .mb { position: absolute; top: 0; background: var(--bar); padding: 0 20px; }
.mb span { opacity: .92; }
.copy { position: absolute; left: 58px; top: 118px; width: 430px; }
.brand { display: flex; align-items: center; gap: 12px; font: 650 21px -apple-system, system-ui; letter-spacing: -.01em; }
.brand img { width: 46px; height: 46px; filter: drop-shadow(0 6px 14px rgba(0,0,0,.28)); }
h1 { margin-top: 30px; font: 800 50px/1.02 -apple-system, "SF Pro Display", system-ui; letter-spacing: -.035em; }
p { margin-top: 18px; font: 400 17px/1.5 -apple-system, system-ui; color: var(--muted); max-width: 390px; }
.chips { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 28px; }
.chip { --glow: 9px; display: inline-flex; align-items: center; gap: 7px; padding: 6px 11px 6px 9px; border-radius: 999px;
  font: 600 12.5px -apple-system, system-ui; background: var(--chip); box-shadow: inset 0 0 0 1px var(--ring); }
.popover { position: absolute; right: 44px; top: 40px; width: 360px; filter: drop-shadow(0 24px 50px var(--shadow)); }
"""
HERO_DARK = """--ink: #F4F4F6; --muted: rgba(244,244,246,.66); --bar: rgba(8,9,16,.42); --edge: rgba(255,255,255,.08);
  --chip: rgba(255,255,255,.07); --ring: rgba(255,255,255,.08); --track: #ECEDF1; --shadow: rgba(0,0,0,.55);
  --wall: radial-gradient(60% 70% at 88% 18%, rgba(74,142,255,.42), transparent 70%),
    radial-gradient(55% 65% at 4% 96%, rgba(217,119,87,.34), transparent 70%),
    radial-gradient(50% 60% at 62% 110%, rgba(16,163,127,.30), transparent 70%), linear-gradient(160deg, #141833, #0C0E18 60%, #0A1A24)"""
HERO_LIGHT = """--ink: #16171B; --muted: rgba(22,23,27,.62); --bar: rgba(255,255,255,.55); --edge: rgba(0,0,0,.06);
  --chip: rgba(255,255,255,.65); --ring: rgba(22,23,27,.06); --track: #3A3D44; --shadow: rgba(0,0,0,.22);
  --wall: radial-gradient(60% 70% at 88% 14%, rgba(100,168,255,.45), transparent 70%),
    radial-gradient(55% 65% at 2% 98%, rgba(240,160,132,.45), transparent 70%),
    radial-gradient(50% 60% at 62% 112%, rgba(63,208,163,.35), transparent 70%), linear-gradient(160deg, #E8EEF8, #F3EEF2 60%, #E6F1EE)"""

TERMINAL_CSS = """
.term { border-radius: 16px; overflow: hidden; background: #0B0C0F; box-shadow: inset 0 0 0 1px rgba(255,255,255,.09), 0 18px 40px rgba(0,0,0,.35); }
.tt { height: 34px; display: flex; align-items: center; gap: 8px; padding: 0 14px; background: linear-gradient(180deg,#1E1F25,#18191E);
  box-shadow: inset 0 -1px 0 rgba(255,255,255,.05); }
.tt i { width: 12px; height: 12px; }
.tt span { margin: 0 auto; transform: translateX(-30px); font: 600 12px -apple-system, system-ui; color: rgba(255,255,255,.45); }
pre { padding: 18px 22px 22px; font: 14px/1.75 ui-monospace, "SF Mono", Menlo, monospace; color: #D7D9E0; }
pre b { color: #fff; }
u { text-decoration: none; color: #6E7487; } s { text-decoration: none; color: #FFC248; }"""
# <b> is typed or bold, <u> is dim and <s> is amber.
TERMINAL = """<u>$</u> <b>headroom</b>
<b>Claude</b>  🟦🟦🟦🟦⬛   82% · renews in 20h ⏳
  ↳ <span style="color:#6AA8FF">plenty</span> · 80% renews unused at this rate
  ↳ <s>⚠ 5-hour session 16% left · resets 10:48 AM · runs out ~10:41 AM, 7m early</s>
<b>Codex</b>   🟨🟨🟨⬛⬛   59% · renews in 4d
  ↳ <s>tight</s> · runs out Fri 4 PM, 21h early
  ↳ <u>5-hour session 90% left · resets 2:12 PM · ~38% spare at this rate</u>
  ↳ <span style="color:#8CC2FF">⏳ 1 reset credit lapses in 3d</span>

<u>$</u> <b>headroom statusline</b>
Claude 🟦🟦🟦🟦⬛ 82% <s>⏱48m</s>  Codex 🟨🟨🟨⬛⬛ 59%

<u>$</u> <b>headroom wait</b> && claude -p "continue the refactor"
<u>⏸ waiting on the 5-hour session · 10:48 AM (48m)</u>"""


def main():
    need_chrome("capture the README images")
    with tempfile.TemporaryDirectory() as tmp:
        raw = fixture_renders(Path(tmp) / "raw")
        MEDIA.mkdir(exist_ok=True)
        for old in MEDIA.glob("*"):
            old.unlink()
        print("Writing media/")
        Images(raw).write()


class Images:
    def __init__(self, raw):
        self.raw = raw

    def src(self, name):
        return self.raw / f"{name}.png"

    def height(self, name, width):
        """How tall a render is when it's drawn `width` wide."""
        w, h = png_size(self.src(name))
        return width * h / w

    def image(self, name, body, height, css=""):
        out = MEDIA / f"{name}.png"
        draw(body, (WIDTH, height), out, CSS + css, scale=2, transparent=True)
        if shutil.which("pngquant"):
            subprocess.run(["pngquant", "--force", "--skip-if-larger", "--quality", "82-96", "--output", out, out],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print(f"  {out.relative_to(ROOT)}")

    def panel(self, name, content, height, css=""):
        self.image(name, f'<div class="panel" style="width:{WIDTH}px;height:{height}px">{content}</div>', height, css)

    def grid(self, name, cells, cols=2, height=None, **crop):
        """A panel of labelled screenshots: (label, render, dot color, its own crop). Without a height they keep
        their own, and each row is as tall as its tallest."""
        width = (INNER - (cols - 1) * GAP) / cols

        def cell(text, render, color=None, own={}):
            cut = {"height": height, **crop, **own}
            return f"<div>{label(text, color)}{shot(self.src(render), **cut)}</div>", 30 + (cut["height"] or self.height(render, width))

        drawn, heights = zip(*(cell(*c) for c in cells))
        rows = [max(heights[i:i + cols]) for i in range(0, len(heights), cols)]
        self.panel(name, f'<div class="grid" style="grid-template-columns:repeat({cols},1fr)">{"".join(drawn)}</div>',
                   round(72 + sum(rows) + (len(rows) - 1) * 30))

    def strip(self, item, wall="#1A2150,#3B2A5C 55%,#0F2F45", angle=115, bar="rgba(8,8,16,.32)", style="", ink=INK):
        """A status item in a menu bar, over a wallpaper."""
        return (f'<div class="wall" style="overflow:hidden;background:linear-gradient({angle}deg,{wall});{style}">'
                f'<div class="mb" style="background:{bar};color:{ink}"><img src="{self.src("statusitem-" + item)}"><span>Tue 10:02</span></div></div>')

    def menu_rows(self, name, options):
        rows = "".join(f'<div class="opt"><span>{html.escape(text)}</span>{self.strip(f"{item}-dark")}</div>' for text, item in options)
        self.panel(name, rows, 72 + len(options) * 64 - 14)

    def hero(self, theme, colors):
        chips = "".join(f'<span class="chip"><i style="--c:{c}"></i>{t}</span>' for t, c in
                        (("Plenty", STATE["plenty"]), ("On track", "var(--track)"), ("Getting tight", STATE["tight"]), ("Very tight", STATE["verytight"])))
        self.image(f"hero-{theme}", f"""<div class="hero" style="{colors}">
  <div class="mb"><img src="{self.src(f'statusitem-{theme}')}"><span>Tue 10:02</span></div>
  <div class="copy">
    <div class="brand"><img src="{ROOT}/assets/icon.svg"><span>Headroom</span></div>
    <h1>Will this week's<br>allowance last?</h1>
    <p>See how much of your Claude and Codex allowance is left, against the time left until it renews. Right in your menu bar.</p>
    <div class="chips">{chips}</div>
  </div>
  <img class="popover" src="{self.src(f'pace-mockup-{theme}')}">
</div>""", 600, HERO_CSS)

    def write(self):
        self.hero("dark", HERO_DARK)
        self.hero("light", HERO_LIGHT)

        place = "height:64px;border-radius:14px;margin-bottom:22px"
        self.panel("menubar", "".join(label(f"{text} wallpaper") + self.strip(*look, style=place, ink=ink) for text, look, ink in (
            ("Dark", ("dark",), INK),
            ("Light", ("light", "#D6E4F7,#F4E2EC 55%,#D8EEE7", 115, "rgba(255,255,255,.5)"), "#16171B"),
            ("Busy", ("dark", "#C2571F,#2C7A4B 35%,#B9C83A 62%,#3A3FB0", 100, "rgba(8,8,16,.3)"), INK))), 382)

        self.grid("pace", [("Plenty available", "pace-plenty-dark", STATE["plenty"]), ("On track", "pace-onpace-dark", STATE["onpace"]),
                           ("Getting tight", "pace-tight-projection-dark", STATE["tight"]),
                           ("Very tight", "pace-verytight-dark", STATE["verytight"])], height=640, fade=82)
        # Four of the welcome window's five steps.
        self.grid("welcome", [("1 · Welcome", "onboarding-1-dark"), ("2 · Pick your tools", "onboarding-2-light"),
                              ("3 · Shape the menu bar", "onboarding-3-light"), ("4 · Tune the 5-hour warning", "onboarding-4-dark")], style=WINDOW)
        # The Limits card's session lane through its states.
        self.grid("session", [("Every session, under the week", "pace-limits-session-dark", STATE["onpace"]),
                              ("Heads-up · runs out before the reset", "pace-limits-runsout-dark", STATE["tight"]),
                              ("75% · amber warning", "pace-limits-amber-dark", STATE["tight"]),
                              ("100% · paused until reset", "pace-limits-blocked-dark", STATE["verytight"])], height=600, fade=84)
        # Each session's peak in the Limits chart, from the card's top through the lane's day labels (the popover
        # header and stats cut off), and the weeks they hit.
        weeks = round(self.height("pastweeks-dark", (INNER - GAP) / 2))
        self.grid("sessions", [("Limits · each 5-hour session", "pace-limits-session-dark", None, dict(height=weeks, fade=86, position="center 20%")),
                               ("Past weeks · sessions that hit the limit", "pastweeks-dark")])
        self.menu_rows("customize", [("Default", "default"), ("Show the percentage", "percent"), ("Meter tracks the 5-hour session", "session"),
                                     ("Whichever is tighter, with percentage", "tighter"), ("Most urgent only, timer always on", "urgent")])
        self.grid("settings", [("Limits card · meter and graph", "settings-3-dark"), ("5-hour session warning", "settings-4-light")], style=WINDOW)
        self.grid("callouts", [("Model cap reached", "pace-cap-empty-dark"), ("Model cap tighter than the week", "pace-cap-tight-light"),
                               ("Early reset", "pace-early-reset-dark"), ("Reset credits expiring", "pace-credits-light")], height=560, position="bottom")
        # Cropped to the banner.
        self.grid("faults", [("Offline", "pace-fault-offline-dark"), ("Signed out", "pace-fault-signedout-light"),
                             ("Format changed", "pace-fault-schema-dark"), ("Service outage", "pace-fault-outage-light"),
                             ("Enterprise plan", "pace-fault-enterprise-dark"), ("CLI not found", "pace-fault-cli-light")], cols=3, height=190, fade=86)
        self.grid("activity", [("Tokens and cost · 24 hours", "activity-all-24h-light"),
                               ("Past weeks", "activity-all-7d-dark", None, dict(position="bottom"))], height=900, fade=90)
        self.share()

        self.grid("runs", [("Runs · a question leads", "runs-mixed-dark"), ("Your turn", "runs-your-turn-dark"),
                           ("Nothing running · the day's receipt", "runs-settled-dark"), ("Light appearance", "runs-working-light")])
        self.grid("run-page", [("Run page · Briefing", "runpage-mixed-4-briefing-dark", STATE["plenty"]),
                               ("Lanes · now, the limit's pause and the finish", "runpage-timeline-1-lanes-dark", STATE["plenty"])])
        # What a run page says when it needs you, it's your turn, it pauses, or the session ended.
        self.grid("run-states", [("An agent is asking", "runpage-input-1-briefing-dark", STATE["verytight"]),
                                 ("Your turn · what's left", "runpage-your-turn-1-briefing-dark"),
                                 ("Paused at the 5-hour limit", "runpage-limit-1-briefing-dark", STATE["tight"]),
                                 ("Left at 95% · a receipt", "runpage-left-1-briefing-dark")])
        # Runs beside the meters in the menu bar.
        self.menu_rows("runs-menubar", [("One run with a plan", "runs-one"), ("No plan: agents finished", "runs-observed"),
                                        ("Several runs", "runs-several"), ("One needs you", "runs-input"),
                                        ("Two need you", "runs-two-input"), ("Gone quiet", "runs-quiet")])

        lights = "".join(f'<i style="background:{c}"></i>' for c in ("#FF5F57", "#FEBC2E", "#28C840"))
        self.panel("terminal", f'<div class="term"><div class="tt">{lights}<span>Terminal</span></div><pre>{TERMINAL}</pre></div>', 496, TERMINAL_CSS)

    def share(self):
        """The share card, and under it the snapshot and the text version."""
        card, snapshot = round(self.height("share-card-claude", INNER)), round(self.height("share-snapshot", (INNER - GAP) * 1.15 / 2.15))
        text = html.escape((self.raw / "share-text.txt").read_text().split("\n\n")[0])
        self.panel("share", f"""{label("Copy Card")}{shot(self.src("share-card-claude"), style=CARD)}
          <div class="row"><div>{label("Copy Snapshot")}{shot(self.src("share-snapshot"), style=CARD)}</div>
          <div>{label("Copy as Text")}<pre>{text}</pre></div></div>""", 72 + 30 + card + 30 + 30 + snapshot, f"""
.row {{ display: grid; grid-template-columns: 1.15fr 1fr; gap: 26px; margin-top: 30px; }}
pre {{ height: {snapshot}px; overflow: hidden; border-radius: 18px; padding: 22px; background: #0A0B0E;
  box-shadow: inset 0 0 0 1px rgba(255,255,255,.08); font: 13px/1.75 ui-monospace, "SF Mono", Menlo, monospace; color: #D7D9E0; white-space: pre-wrap; }}""")


if __name__ == "__main__":
    main()
