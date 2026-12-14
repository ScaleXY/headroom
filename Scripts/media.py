"""What the media scripts share: checking for tools, the app's fixture renders, the HTML pieces their
pages are laid out from, and headless Chrome to draw them."""
import html
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
INK = "#F4F4F6"
STATE = {"plenty": "#6AA8FF", "onpace": "#ECEDF1", "tight": "#FFC248", "verytight": "#FF6982"}

# Both sets of pages start from this; each adds its own sizes. A label is the line over a screenshot.
BASE_CSS = f"""
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
body {{ font-family: -apple-system, "SF Pro Text", system-ui, sans-serif; -webkit-font-smoothing: antialiased; color: {INK}; }}
.label {{ display: flex; align-items: center; font: 600 13px/1 ui-monospace, "SF Mono", Menlo, monospace; text-transform: uppercase; }}
i {{ width: 8px; height: 8px; border-radius: 50%; flex: none; background: var(--c); box-shadow: 0 0 var(--glow) var(--c); }}
.shot {{ overflow: hidden; position: relative; }}
.shot img {{ display: block; width: 100%; }}
"""


def run(*cmd, **kw):
    subprocess.run([str(c) for c in cmd], check=True, **kw)


def quietly(*cmd, **kw):
    run(*cmd, stdout=subprocess.DEVNULL, **kw)


def need_chrome(purpose):
    if not Path(CHROME).exists():
        sys.exit(f"Google Chrome is needed to {purpose}.")


def need(*tools, brew, purpose=""):
    for tool in tools:
        if not shutil.which(tool):
            sys.exit(f"{tool} is needed{purpose} (brew install {brew}).")


def render(product, *args):
    """Builds one of the app's renderers and runs it."""
    quietly("swift", "build", "--product", product, cwd=ROOT)
    quietly(ROOT / ".build/debug" / product, *args)


def fixture_renders(out):
    """Every UI state, drawn offscreen into `out` with demo data (never live data)."""
    render("HeadroomApp", "--render", "all", "--out", out)
    return out


def png_size(path):
    """Pixel width and height from a PNG header."""
    with open(path, "rb") as f:
        head = f.read(24)
    return int.from_bytes(head[16:20], "big"), int.from_bytes(head[20:24], "big")


def draw(body, size, out, css="", scale=1, transparent=False):
    """Headless Chrome's screenshot of an HTML body at `size` CSS pixels. Its own profile, so a Chrome already
    open can't take the launch over; judged by the file it wrote, since Chrome 157 exits 2 from its teardown even then."""
    width, height = size
    pixels = round(width * scale), round(height * scale)
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "page.html"
        page.write_text(f"<!doctype html><meta charset=utf-8><style>{css}</style>"
                        f"<body style='width:{width}px;height:{height}px'>{body}</body>")
        for _ in range(3):
            out.unlink(missing_ok=True)
            subprocess.run([CHROME, f"--user-data-dir={tmp}/profile", "--headless=new", "--disable-gpu", "--hide-scrollbars",
                            f"--force-device-scale-factor={scale}", f"--window-size={width},{height}", f"--screenshot={out}",
                            "--allow-file-access-from-files", *["--default-background-color=00000000"] * transparent, page.as_uri()],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            if out.exists() and png_size(out) == pixels:
                return
    sys.exit(f"Chrome couldn't draw {out} at {pixels[0]}x{pixels[1]}")


def encode(inputs, graph, out, seconds, level="4.0", rate="11M", most="12M", buffer="24M"):
    """H.264 High at 30 fps with the silent stereo AAC track app previews need."""
    run("ffmpeg", "-y", "-loglevel", "error", *inputs, "-f", "lavfi", "-t", f"{seconds:.3f}",
        "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-filter_complex", graph,
        "-map", "[out]", "-map", f"{inputs.count('-i')}:a", "-t", f"{seconds:.3f}",
        "-c:v", "libx264", "-profile:v", "high", "-level", level, "-preset", "slow", "-pix_fmt", "yuv420p",
        "-b:v", rate, "-maxrate", most, "-bufsize", buffer, "-r", "30",
        "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-movflags", "+faststart", out)


def label(text, color=None):
    """The line over a screenshot, with a glowing dot when it has a color."""
    dot = f'<i style="--c:{color}"></i>' if color else ""
    return f'<div class="label">{dot}{html.escape(text)}</div>'


def shot(src, height=None, fade=80, position="top", style=""):
    """A screenshot as wide as its box, optionally cut to `height` px with a soft fade over what's past `fade`
    percent. A render shorter than the cut is enlarged to fill it, or keeps its size without a position."""
    image = ""
    if height:
        towards = "0deg" if position == "bottom" else "180deg"
        style += f"height:{height}px;-webkit-mask-image:linear-gradient({towards},#000 {fade}%,transparent)"
        image = f' style="height:100%;object-fit:cover;object-position:{position}"' if position else ""
    return f'<div class="shot" style="{style}"><img src="{src}"{image}></div>'
