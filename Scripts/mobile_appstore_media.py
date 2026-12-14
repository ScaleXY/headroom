#!/usr/bin/env python3
"""Turns the raw captures from Scripts/mobile_appstore_capture.py into the App Store assets for
Headroom on iPhone, iPhone Duo, iPad and Apple Watch, in appstore/mobile/:

- 1-normal/     The screenshots exactly as the simulator drew them, and the app previews as
                recorded, trimmed and encoded to the sizes App Store Connect accepts.
- 2-captioned/  The same screenshots and previews on one uniform brand color, with a headline
                and a device frame, exported at the same App Store sizes.
- creative/     The product page header and search results assets (images and looping videos),
                and the universal 16:9 image that can serve as both.

Static layers are laid out as HTML and drawn by headless Chrome; ffmpeg composes the videos.
Run with `make mobile-appstore`. Needs Google Chrome, ffmpeg and ImageMagick.
"""
import html
import json
import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import NamedTuple

sys.path.insert(0, str(Path(__file__).parent))
from media import BASE_CSS, ROOT, STATE, draw, need, need_chrome, png_size, run

RAW = ROOT / "build/appstore-mobile/raw"
OUT = ROOT / "appstore/mobile"
SETS = "1-normal", "2-captioned"
ICON = ROOT / "Mobile/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png"

BG = "2F6DF6"           # the captioned set's one background color
PAGE = "0x141619"       # the app's dark page color, behind the Duo's letterboxed previews
FONT = "-apple-system, 'SF Pro Display', system-ui, sans-serif"

# Where each set of screenshots goes: folder, raw device, App Store size.
SCREEN_TARGETS = [
    ("iphone-dynamic-island-medium-1206x2622", "iphone", (1206, 2622)),
    ("iphone-duo-outer-display-1398x2034", "duo", (1398, 2034)),
    ("ipad-13-inch-2752x2064", "ipad", (2752, 2064)),
    ("watch-ultra-4-422x514", "watch-ultra-4", (422, 514)),
    ("watch-series-12-416x496", "watch-series-12", (416, 496)),
    ("watch-series-9-396x484", "watch-series-9", (396, 484)),
    ("watch-series-6-368x448", "watch-se-3", (368, 448)),
    ("watch-series-3-312x390", "watch-se-3", (312, 390)),
]
PREVIEW_TARGETS = [
    ("iphone-dynamic-island-medium-886x1920", "iphone", (886, 1920)),
    ("iphone-duo-886x1920", "duo", (886, 1920)),
    ("ipad-13-inch-1600x1200", "ipad", (1600, 1200)),
]
SCREENS = {device: size for _, device, size in SCREEN_TARGETS}

# Headlines: (eyebrow, headline). Short phrases that add to the picture, not describe it. Screenshots are
# numbered per device, so they're found by the name after the number, or a device's own.
CAPTIONS = {
    "now": ("Claude & Codex limits", "Will this week’s allowance last?"),
    "pace": ("Not just a percentage", "Know when to use more, or ease off."),
    "session": ("5-hour sessions", "The limit you hit first, front and center."),
    "burn": ("Burn-o-meter", "See how fast you’re burning."),
    "history": ("History", "Every week and session, remembered."),
    "on-pace": ("Every account", "Work and personal, each with its own limits."),
    "activity": ("Activity", "See where the tokens go."),
    "activity-week": ("At API prices", "What your usage is worth."),
    "activity-month": ("At API prices", "What a month of usage is worth."),
    "lock-screen": ("Live Activity", "Your session, right on the Lock Screen."),
    "light-account": ("Light or dark", "Easy on the eyes, day or night."),
    "macs": ("Every Mac", "Several Macs. One answer."),
    "light": ("Light or dark", "Easy on the eyes, day or night."),
    "ipad-light": ("Made for iPad", "Every account, on one screen."),
}
# The ten watch screenshots, from the pages the watch flow captured (most urgent account first).
WATCH = [
    ("01-session", "codex-top", "Your 5-hour session, on your wrist."),
    ("02-warning", "claude-top", "A heads-up before it runs out."),
    ("03-paused", "paused-top", "Know exactly when you’re back."),
    ("04-accounts", "team-top", "Every account, one swipe away."),
    ("05-week", "codex-week", "A forecast for the whole week."),
    ("06-plenty", "claude-week", "Room to spare? Spend it."),
    ("07-tight", "paused-week", "Ease off before it runs out."),
    ("08-on-pace", "team-week", "Right on track."),
    ("09-sessions", "codex-foot", "Recent sessions at a glance."),
    ("10-updated", "claude-foot", "Always the latest from your Mac."),
]
PREVIEW_CAPTIONS = {
    "Pace": ("Your week, at a glance", "Will this week’s allowance last?"),
    "Session": ("5-hour sessions", "Never get cut off mid-task."),
    "Activity": ("Activity", "See where the tokens go."),
}

# Device frames, as fractions: text sizes of the canvas width, spacing of its height, the bezel
# and screen corners of the screen width.
STYLES = {
    "iphone": dict(top=0.050, eyebrow=0.031, headline=0.076, lines=2, gap=0.030, bottom=0.028, bezel=0.030, radius=0.135, maxw=0.84),
    "duo": dict(top=0.050, eyebrow=0.028, headline=0.064, lines=2, gap=0.030, bottom=0.030, bezel=0.026, radius=0.075, maxw=0.88),
    "ipad": dict(top=0.055, eyebrow=0.015, headline=0.038, lines=1, gap=0.034, bottom=0.050, bezel=0.022, radius=0.036, maxw=0.90),
    "watch": dict(top=0.050, eyebrow=0, headline=0.066, lines=2, gap=0.030, bottom=0.050, bezel=0.075, radius=0.19, maxw=0.90),
}


def opaque(path, size):
    """App Store Connect rejects alpha channels: make it 8-bit RGB, and check the size."""
    run("magick", path, "-auto-orient", "-strip", "-background", "black", "-alpha", "remove", "-alpha", "off",
        "-depth", "8", "-define", "png:color-type=2", path)
    if png_size(path) != size:
        sys.exit(f"{path}: {png_size(path)} is not {size}")


def picture(body, size, out):
    draw(body, size, out, BASE_CSS)
    opaque(out, size)


def emptied(*folders):
    for folder in folders:
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir(parents=True)


# MARK: Layout

def box(x, y, w, h, style, inner=""):
    return f'<div style="position:absolute;left:{x}px;top:{y}px;width:{w}px;height:{h}px;{style}">{inner}</div>'


def backdrop(background):
    return f'<div style="position:absolute;inset:0;background:{background}"></div>'


def text(words, font, style):
    return f'<div style="font:{font} {FONT};{style}">{html.escape(words)}</div>'


class Device:
    """A framed device at most `height` by `max_width` px with its bezel. Its screen's sides are even, as video needs."""

    def __init__(self, name, height, max_width=math.inf, screen=None):
        w, h = screen or SCREENS[name]
        style, ratio = STYLES[name.split("-")[0]], w / h
        sh = height / (1 + 2 * style["bezel"] * ratio)
        sw = sh * ratio
        if sw * (1 + 2 * style["bezel"]) > max_width:
            sw = max_width / (1 + 2 * style["bezel"])
            sh = sw / ratio
        self.sw, self.sh = round(sw / 2) * 2, round(sh / 2) * 2
        self.bezel, self.radius = round(self.sw * style["bezel"]), round(self.sw * style["radius"])
        self.width, self.height = self.sw + 2 * self.bezel, self.sh + 2 * self.bezel
        self.island = name == "iphone"

    def at(self, x, y):
        self.x, self.y = x, y
        self.screen = x + self.bezel, y + self.bezel, self.sw, self.sh
        return self

    def frame(self, shadow=""):
        """The bezel, reaching 2 px over the screen to hide the seam, and the Dynamic Island."""
        bezel = box(self.x, self.y, self.width, self.height,
                    f"border-radius:{self.radius + self.bezel}px;border:{self.bezel + 2}px solid #0B0B0E;{shadow}")
        if not self.island:
            return bezel
        x, y, sw, sh = self.screen
        w, h = round(sw * .31), round(sh * .042)
        return bezel + box(round(x + (sw - w) / 2), round(y + sh * .0125), w, h, f"border-radius:{h}px;background:#000")

    def showing(self, screen):
        """The whole device, its shadow under it and its screen filled by some CSS."""
        ring, drop = max(1, round(self.bezel * .1)), round(self.height * .03)
        return box(*self.screen, f"border-radius:{self.radius}px;{screen}") + self.frame(
            f"box-shadow:0 0 0 {ring}px rgba(255,255,255,.28), 0 {drop}px {round(self.height * .06)}px rgba(6,16,64,.42)")

    def picturing(self, path):
        return self.showing(f"content:url({path.as_uri()})")


def captioned(name, canvas, screen, caption):
    """The copy for the top of a captioned canvas, and the device that fills the rest."""
    s = STYLES[name.split("-")[0]]
    W, H = canvas
    eyebrow, headline = (round(W * s[part]) for part in ("eyebrow", "headline"))
    top = round(H * s["top"])
    device_top = top + (eyebrow * 1.25 + eyebrow * .45) + headline * 1.06 * s["lines"] + H * s["gap"]
    room = H - device_top - H * s["bottom"]
    device = Device(name, room, W * s["maxw"], screen)
    device.at(round((W - device.width) / 2), round(device_top + (room - device.height) / 2))
    copy = text(caption[1], f"800 {headline}px/1.06", "letter-spacing:-.02em;color:#fff;text-wrap:balance")
    if eyebrow:
        copy = text(caption[0], f"700 {eyebrow}px/1.25", "letter-spacing:.13em;text-transform:uppercase;"
                    f"color:rgba(255,255,255,.78);margin-bottom:{round(eyebrow * .45)}px") + copy
    # An explicit width: Chrome's window is never narrower than about 500 px, wider than a watch canvas.
    return (f'<div style="position:absolute;left:0;width:{W}px;top:{top}px;text-align:center;padding:0 {round(W * .06)}px">'
            f'{copy}</div>'), device


# MARK: Screenshots

def upright(src, size, out):
    """A raw shot at the App Store size. Landscape iPad shots arrive in the portrait framebuffer
    with an EXIF orientation, which -auto-orient applies; the Series 3 size is the SE 3 shot
    scaled down onto black (the watch app's background)."""
    run("magick", src, "-auto-orient", "-strip", out)
    if png_size(out) != size:
        fit = "{}x{}".format(*size)
        run("magick", out, "-filter", "Lanczos", "-resize", fit, "-background", "black", "-gravity", "center", "-extent", fit, out)
    opaque(out, size)


def screenshots():
    for folder, device, size in SCREEN_TARGETS:
        raw = {p.stem: p for p in sorted((RAW / device / "screens").glob("*.png"))}
        if not raw:
            print(f"  (no raw screenshots for {device}; run Scripts/mobile_appstore_capture.py)")
            continue
        normal, framed = (OUT / part / folder for part in SETS)
        emptied(normal, framed)
        if device.startswith("watch"):
            picks = [(name, raw[src], ("", headline)) for name, src, headline in WATCH if src in raw]
        else:
            picks = [(name, src, CAPTIONS.get(f"{device}-{name[3:]}") or CAPTIONS.get(name[3:], ("", ""))) for name, src in raw.items()]
        for name, src, caption in picks:
            out = normal / f"{name}.png"
            upright(src, size, out)
            copy, frame = captioned(device, size, size, caption)
            picture(backdrop(f"#{BG}") + copy + frame.picturing(out), size, framed / out.name)
        print(f"  {folder}: {len(picks)} + {len(picks)}")


# MARK: Previews

class Clip(NamedTuple):
    """A recorded flow, trimmed to its marks, and the filter that turns a landscape one upright."""
    src: Path
    start: float
    length: float
    turn: str

    def input(self, length):
        return ["-ss", f"{self.start:.3f}", "-t", f"{length:.3f}", "-i", self.src]


def still(path, *args):
    return ["-loop", "1", "-framerate", "30", *args, "-i", path]


def encode(inputs, graph, out, seconds, level="4.0", rate="11M", most="12M", buffer="24M"):
    """H.264 High at 30 fps with the silent stereo AAC track app previews need."""
    run("ffmpeg", "-y", "-loglevel", "error", *inputs, "-f", "lavfi", "-t", f"{seconds:.3f}",
        "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-filter_complex", graph,
        "-map", "[out]", "-map", f"{inputs.count('-i')}:a", "-t", f"{seconds:.3f}",
        "-c:v", "libx264", "-profile:v", "high", "-level", level, "-preset", "slow", "-pix_fmt", "yuv420p",
        "-b:v", rate, "-maxrate", most, "-bufsize", buffer, "-r", "30",
        "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-movflags", "+faststart", out)


def preview_clip(device, name):
    folder = RAW / device / "previews"
    info = folder / f"{name}.json"
    if not info.exists():
        return None
    m = json.loads(info.read_text())
    start, end = (m[mark] - m["recordingStarted"] for mark in ("start", "end"))
    length = min(end - start, 29.5)
    if length < 15:
        print(f"  ({device} {name} is only {length:.1f} s; App Store previews need 15 s)")
    return Clip(folder / f"{name}.mov", max(start, 0), length, "transpose=2," if m.get("landscape") else "")


def previews(work):
    for folder, device, (W, H) in PREVIEW_TARGETS:
        clips = [(i, name, clip) for i, name in enumerate(PREVIEW_CAPTIONS, 1) if (clip := preview_clip(device, name))]
        if not clips:
            continue
        normal, framed = (OUT / part / "previews" / folder for part in SETS)
        emptied(normal, framed)
        # As recorded, the iPhone fills the frame (3 px trimmed off each end), the iPad scales
        # exactly, and the Duo's wider outer display sits on the app's page color.
        fit = (f"scale={W}:-2:flags=lanczos,pad={W}:{H}:(ow-iw)/2:(oh-ih)/2:color={PAGE}" if device == "duo"
               else f"scale={W}:{H}:force_original_aspect_ratio=increase:flags=lanczos,crop={W}:{H}")
        for i, name, clip in clips:
            length, out = clip.length, f"{i}-{name.lower()}.mp4"
            fades = f"fade=t=in:st=0:d=0.3,fade=t=out:st={length - 0.35:.3f}:d=0.35,format=yuv420p[out]"
            encode(clip.input(length), f"[0:v]fps=30,{clip.turn}{fit},setsar=1,{fades}", normal / out, length)
            # Captioned: the recording inside a device frame on the brand color, under a headline. The
            # overlay is all of it but a hole of the screen's shape, cut by a shadow that reaches past the canvas.
            copy, frame = captioned(device, (W, H), SCREENS[device], PREVIEW_CAPTIONS[name])
            overlay = work / "frame.png"
            hole = f"box-shadow:0 0 0 {max(frame.width, frame.height) * 4}px #{BG}"
            draw(frame.showing(hole) + copy, (W, H), overlay, BASE_CSS, transparent=True)
            x, y, w, h = frame.screen
            encode(clip.input(length) + still(overlay),
                   f"color=c=0x{BG}:s={W}x{H}:r=30[bg];[0:v]fps=30,{clip.turn}scale={w}:{h}:flags=lanczos,setsar=1[v];"
                   f"[bg][v]overlay={x}:{y}:shortest=1[b];[b][1:v]overlay=0:0:shortest=1,{fades}", framed / out, length)
        print(f"  previews/{folder}: {len(clips)} + {len(clips)}")


# MARK: Creative assets (product page header, search results, universal)

BACKGROUND = backdrop("radial-gradient(48% 70% at 88% 12%, rgba(74,142,255,.42), transparent 70%),"
                      "radial-gradient(42% 64% at 8% 92%, rgba(255,194,72,.20), transparent 70%),"
                      "radial-gradient(36% 56% at 60% 108%, rgba(255,105,130,.16), transparent 70%),"
                      "linear-gradient(160deg, #10162B, #090B12 58%, #0B1220)")


def meter(x, y, w, h):
    gap = round(w * .022)
    cell = (w - gap * 4) / 5
    lit = f"background:{STATE['plenty']};box-shadow:0 0 {round(h * .9)}px {STATE['plenty']}"
    return box(x, y, w, h, "", "".join(
        box(round(i * (cell + gap)), 0, round(cell), h, f"border-radius:{round(h * .32)}px;{lit if i < 3 else 'background:rgba(255,255,255,.12)'}")
        for i in range(5)))


def headline(size):
    return text(CAPTIONS["now"][1], f"800 {size}px/1.04", "letter-spacing:-.032em;color:#F5F5F7;text-wrap:balance")


def centered(W, width, top, icon, size, meter_w):
    """The icon, the two-line headline and the meter, centered in the safe area."""
    head_top = top + icon + round(size * .3)
    return (box((W - icon) // 2, top, icon, icon, f"content:url({ICON.as_uri()});border-radius:{round(icon * .225)}px;"
                f"box-shadow:0 {round(icon * .12)}px {round(icon * .27)}px rgba(0,0,0,.45)")
            + f'<div style="position:absolute;left:{(W - width) // 2}px;top:{head_top}px;width:{width}px;text-align:center">{headline(size)}</div>'
            + meter((W - meter_w) // 2, head_top + round(size * 1.04 * 2) + round(size * .42), meter_w, round(size * .27)))


def search(k, phone, watch):
    """The search results layout at `k` times its largest size: the phone, everything up to it, and the
    watch, which sits in front of the phone, so the video version draws it above the recording."""
    def px(n):
        return round(n * k)

    size = px(124)
    copy = (text("Headroom for iPhone, iPad & Apple Watch", f"700 {round(size * .26)}px/1.2", "letter-spacing:.14em;"
                 f"text-transform:uppercase;color:rgba(244,244,246,.62);margin-bottom:{round(size * .22)}px") + headline(size)
            + text("See what’s left of your Claude and Codex plans against the time left.", f"500 {px(52)}px/1.35",
                   f"margin-top:{round(size * .3)}px;color:rgba(244,244,246,.66);text-wrap:balance"))
    frame = Device("iphone", px(1560)).at(px(2290), px(1280) - px(1560) // 2)
    glow = box(px(1900), px(380), px(1700), px(1800), "background:radial-gradient(closest-side, rgba(74,142,255,.30), transparent)")
    left = f'<div style="position:absolute;left:{px(836) + px(70)}px;top:{px(765) + px(150)}px;width:{px(1240)}px">{copy}</div>'
    front = Device("watch-ultra-4", px(560)).at(px(2860), px(1480)).picturing(watch) if watch.exists() else ""
    return frame, BACKGROUND + glow + left + frame.picturing(phone), front


def creative(work):
    out = OUT / "creative"
    emptied(out)
    phone, pad = (OUT / "1-normal" / SCREEN_TARGETS[i][0] / "01-now.png" for i in (0, 2))
    watch = OUT / "1-normal" / SCREEN_TARGETS[3][0] / "01-session.png"
    if not (phone.exists() and pad.exists()):
        print("  (creative assets need the iPhone and iPad screenshots)")
        return

    # Product page header, 21:9. The icon, headline and meter stay inside the art safe area (a
    # centered 1646 x 661 box in Apple's template); the devices either side may crop away.
    header = W, H = 3840, 1646
    header_phone, header_pad = Device("iphone", 1346).at(290, 150), Device("ipad", 820)
    header_pad.at(W - header_pad.width - 120, (H - 820) // 2)
    header_html = BACKGROUND + header_phone.picturing(phone) + header_pad.picturing(pad) + centered(W, 1646, 503, 120, 138, 600)
    picture(header_html, header, out / "header-3840x1646.png")

    # Search results, 3:2 at the largest size. The copy sits inside the art safe area (a centered
    # 2168 x 1030 box); the phone and the watch run past it top and bottom.
    _, behind, front = search(1, phone, watch)
    picture(behind + front, (3840, 2560), out / "search-results-3840x2560.png")

    # Universal 16:9, for both placements. Safe area: 1402 x 962 at (1921, 660).
    W, H = 5244, 2950
    pad_frame = Device("ipad", 1240)
    picture(BACKGROUND + Device("iphone", 2240).at(560, 355).picturing(phone)
            + pad_frame.at(W - pad_frame.width - 170, 855).picturing(pad) + centered(W, 1402, 676, 130, 132, 560),
            (W, H), out / "universal-5244x2950.png")
    print("  creative: header, search results and universal images")

    # Videos: the same layouts with the screens playing recordings that open on a still hold.
    clips = [preview_clip(d, "Activity") for d in ("iphone", "ipad")]
    if not all(clips):
        print("  (creative videos need the iPhone and iPad Activity recordings)")
        return
    loop_video(out / "header-3840x1646.mp4", header, header_html, "", list(zip(clips, (header_phone, header_pad))), work, "36M")
    # Search results video at 1920 x 1280, the smallest accepted 3:2 size, to keep the file light.
    frame, behind, front = search(0.5, phone, watch)
    loop_video(out / "search-results-1920x1280.mp4", (1920, 1280), behind, front,
               [(preview_clip("iphone", "Pace") or clips[0], frame)], work, "16M")
    print("  creative: header and search results videos")


def loop_video(out, size, behind, front, playing, work, rate):
    """Recordings rounded to their screens between a base layer and the bezels, cross-fading back
    into the opening hold over the last 0.8 s so the video loops without a jump."""
    base, top = work / "base.png", work / "top.png"
    draw(behind, size, base, BASE_CSS)
    draw("".join(device.frame() for _, device in playing) + front, size, top, BASE_CSS, transparent=True)
    length = min(29.0, *(clip.length for clip, _ in playing))
    inputs, chains, last = still(base, "-t", f"{length:.3f}"), "", "0:v"
    for i, (clip, device) in enumerate(playing):
        x, y, w, h = device.screen
        mask = work / f"mask-{i}.png"
        run("magick", "-size", f"{w}x{h}", "xc:black", "-fill", "white", "-draw",
            f"roundrectangle 0,0 {w - 1},{h - 1} {device.radius},{device.radius}", mask)
        inputs += clip.input(length) + still(mask)
        chains += (f"[{1 + 2 * i}:v]fps=30,{clip.turn}scale={w}:{h}:flags=lanczos,setsar=1,format=yuva420p[v{i}];"
                   f"[{2 + 2 * i}:v]format=gray,scale={w}:{h}[m{i}];[v{i}][m{i}]alphamerge[r{i}];"
                   f"[{last}][r{i}]overlay={x}:{y}:shortest=1[b{i}];")
        last = f"b{i}"
    chains += (f"[{last}][{1 + 2 * len(playing)}:v]overlay=0:0:shortest=1,format=yuv420p,split[main][head];"
               "[head]trim=0:0.8,setpts=PTS-STARTPTS[h];"
               f"[main][h]xfade=transition=fade:duration=0.8:offset={length - 0.8:.3f}[out]")
    encode(inputs + still(top), chains, out, length, level="5.1", rate=rate, most="40M", buffer="80M")


# MARK: Main

def probe(path):
    """Size, duration, frame rate and audio of a video, as ffprobe reports them."""
    out = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path]))
    video, audio = (next((s for s in out["streams"] if s["codec_type"] == kind), {}) for kind in ("video", "audio"))
    num, den = map(int, video["avg_frame_rate"].split("/"))
    return dict(size=(video["width"], video["height"]), seconds=float(out["format"]["duration"]), fps=num / den,
                profile=video.get("profile"), level=video.get("level"), channels=audio.get("channels"),
                audio=audio.get("codec_name"), mb=int(out["format"]["size"]) / 1e6)


def verify():
    """Checks every file against what App Store Connect accepts, and prints what was made."""
    problems = []
    for folder, _, size in SCREEN_TARGETS:
        for part in SETS:
            files = sorted((OUT / part / folder).glob("*.png"))
            bad = [f.name for f in files if png_size(f) != size]
            if len(files) != 10 or bad:
                problems.append(f"{part}/{folder}: {len(files)} screenshots, wrong size: {bad}")

    def check(folder, accepts):
        for f in sorted((OUT / folder).glob("*.mp4")):
            if not accepts(m := probe(f)):
                problems.append(f"{folder}/{f.name}: {m}")

    for folder, _, size in PREVIEW_TARGETS:
        for part in SETS:
            check(f"{part}/previews/{folder}", lambda m: m["size"] == size and 15 <= m["seconds"] <= 30 and abs(m["fps"] - 30) < 0.01
                  and m["channels"] == 2 and m["audio"] == "aac" and m["level"] <= 40)
    check("creative", lambda m: 5 <= m["seconds"] <= 30)
    print("All files match the App Store specifications." if not problems else "Problems:\n  " + "\n  ".join(problems))


def main():
    need("ffmpeg", "ffprobe", "magick", brew="ffmpeg imagemagick")
    need_chrome("draw the captioned assets")
    if not RAW.exists():
        sys.exit("No raw captures yet: run Scripts/mobile_appstore_capture.py first.")
    print("Writing appstore/mobile/")
    # Each device's folders are replaced only when it has raw captures, so a partial capture
    # (say, no watchOS runtime) keeps the other devices' files as they were.
    with tempfile.TemporaryDirectory() as tmp:
        screenshots()
        previews(Path(tmp))
        creative(Path(tmp))
    verify()


if __name__ == "__main__":
    main()
