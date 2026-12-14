#!/usr/bin/env python3
"""Captures the raw App Store screenshots and app preview recordings for Headroom on iPhone,
iPhone Duo, iPad and Apple Watch, into build/appstore-mobile/raw/.

1. Generates Mobile/HeadroomScreenshots.xcodeproj (Mobile/screenshots.yml: the app plus UI test
   bundles) and builds it unsigned for the simulators, on sample data (HEADROOM_CLOUDKIT=NO).
2. Makes (or reuses) one "Headroom Capture" simulator per App Store size, in US English with
   12-hour time, and boots it in a fixed-offset zone where the clock reads 9:41. The zone covers
   the whole simulator, so the Lock Screen and the Live Activity agree with the app.
3. Runs the screenshot flows (Mobile/UITests), which write PNGs straight to the raw folder.
4. Records each app preview flow with `simctl io recordVideo`, rebooting first so every preview
   starts at 9:41, and keeps the start and end marks the flow logs, for trimming.

Then `Scripts/mobile_appstore_media.py` turns the raw captures into appstore/mobile/. Run both
with `make mobile-appstore`. Needs Xcode with the iOS, iPhone Duo and watchOS simulator runtimes,
and XcodeGen.
"""
import argparse
import datetime
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build/appstore-mobile"
RAW = BUILD / "raw"
# For each kind of device: the scheme, the platform, and the screenshot flow with the seconds it takes to reach 9:41.
KINDS = {
    "ios": ("HeadroomScreenshots", "iOS Simulator", "HeadroomScreenshotUITests/ScreenshotTests", 40),
    "watch": ("HeadroomWatchScreenshots", "watchOS Simulator", "HeadroomWatchScreenshotUITests/WatchCaptureTests/testScreenshots", 45),
}

# One simulator per App Store size; the previews record the Duo's outer `display`, by its size in pixels.
DEVICES = {
    "iphone": dict(type="iPhone-18-Pro"),
    "duo": dict(type="iPhone-Duo", display=(1398, 2034)),
    "ipad": dict(type="iPad-Pro-13-inch-M5-12GB", landscape=True),
    "watch-ultra-4": dict(type="Apple-Watch-Ultra-4-49mm"),
    "watch-series-12": dict(type="Apple-Watch-Series-12-46mm"),
    "watch-series-9": dict(type="Apple-Watch-Series-9-45mm"),
    # Series 6 can't run watchOS 27; SE 3 (44 mm) has the same 368 x 448 screen.
    "watch-se-3": dict(type="Apple-Watch-SE-3-44mm"),
}
PREVIEWS = ["Pace", "Session", "Activity"]


def kind_of(key):
    return "watch" if key.startswith("watch") else "ios"


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def simctl(*args, **kw):
    subprocess.run(["xcrun", "simctl", *args], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kw)


def simctl_output(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True)


def simulators():
    """Every simulator, with the runtime it belongs to."""
    return [{**d, "runtime": runtime} for runtime, devices in json.loads(simctl_output("list", "-j", "devices"))["devices"].items() for d in devices]


# MARK: Simulators

def device_for(key):
    """This size's simulator on the newest available runtime that supports it, made if it's not there yet."""
    type_id = "com.apple.CoreSimulator.SimDeviceType." + DEVICES[key]["type"]
    runtimes = [r for r in json.loads(simctl_output("list", "-j", "runtimes"))["runtimes"] if r.get("isAvailable")
                and any(d["identifier"] == type_id for d in r.get("supportedDeviceTypes", []))]
    if not runtimes:
        sys.exit(f"No simulator runtime supports {type_id}. Install it in Xcode → Settings → Components.")
    runtime = max(runtimes, key=lambda r: [int(x) for x in r["version"].split(".")])
    name = f"Headroom Capture {key}"
    for d in simulators():
        if d["name"] == name and d["runtime"] == runtime["identifier"] and d.get("isAvailable"):
            return d["udid"], runtime["name"]
    return simctl_output("create", name, type_id, runtime["identifier"]).strip(), runtime["name"] + " (new)"


def boot(udid, tz=None):
    simctl("boot", udid, env={**os.environ, **({"SIMCTL_CHILD_TZ": tz} if tz else {})})
    simctl("bootstatus", udid, "-b")


def shutdown(udid):
    if any(d["udid"] == udid and d["state"] == "Booted" for d in simulators()):
        simctl("shutdown", udid)


def configure(udid):
    """US English and 12-hour time, so the status bar reads 9:41 and times read 1:53 PM."""
    boot(udid)
    for setting in ("AppleLocale -string en_US", "AKLastLocale -string en_US", "AppleICUForce24HourTime -bool NO", "AppleLanguages -array en"):
        simctl("spawn", udid, "defaults", "write", "-g", *setting.split())
    shutdown(udid)


def zone_reading(hour, minute, lead):
    """A fixed-offset zone ("GMT+1014") in which it will be hour:minute `lead` seconds from now."""
    then = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=lead)
    offset = (hour * 60 + minute) - (then.hour * 60 + then.minute)
    if offset > 14 * 60:
        offset -= 24 * 60
    if offset < -12 * 60:
        offset += 24 * 60
    return "GMT%s%02d%02d" % ("-" if offset < 0 else "+", *divmod(abs(offset), 60))


def fresh_boot(key, udid, lead):
    """Reboots in a zone where it's 9:41 `lead` seconds from now; pins full signal and battery."""
    ios = kind_of(key) == "ios"
    shutdown(udid)
    tz = zone_reading(9, 41, lead + (20 if ios else 0))
    if ios:
        # A moment after waking, the Lock Screen clock switches to the zone the previous boot left
        # behind, so boot once in the new zone first.
        boot(udid, tz)
        time.sleep(3)
        shutdown(udid)
    boot(udid, tz)
    if ios:
        simctl("ui", udid, "appearance", "dark")
        simctl("status_bar", udid, "override", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3", "--cellularMode", "active",
               "--cellularBars", "4", "--batteryState", "discharging", "--batteryLevel", "100", "--operatorName", "")
    time.sleep(4)
    return tz


def display_args(udid, size):
    """Points recordVideo at the framebuffer of the given pixel size (the Duo's outer display)."""
    for block in simctl_output("io", udid, "enumerate").split("Port:"):
        m = re.search(r"UUID: (\S+)", block)
        if m and f"Default width: {size[0]}" in block and f"Default height: {size[1]}" in block:
            return [f"--display={m.group(1)}"]
    return []


# MARK: Tests

def xcodebuild(action, kind, destination, *args, logfile, **kw):
    """Runs one of the screenshot schemes into a log, and says whether it worked."""
    with open(logfile, "w") as f:
        return subprocess.run(["xcodebuild", action, "-project", str(ROOT / "Mobile/HeadroomScreenshots.xcodeproj"), "-scheme", KINDS[kind][0],
                               "-destination", destination, "-derivedDataPath", str(BUILD / f"dd-{kind}"), *args],
                              stdout=f, stderr=subprocess.STDOUT, **kw).returncode == 0


def build(kinds):
    log("Generating Mobile/HeadroomScreenshots.xcodeproj")
    subprocess.run(["xcodegen", "generate", "--spec", "screenshots.yml"], cwd=ROOT / "Mobile", check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for kind in kinds:
        scheme, platform, *_ = KINDS[kind]
        log(f"Building {scheme} for the {platform}")
        logfile = BUILD / f"build-{kind}.log"
        if not xcodebuild("build-for-testing", kind, f"generic/platform={platform}", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual",
                          "DEVELOPMENT_TEAM=", "HEADROOM_CLOUDKIT=NO", logfile=logfile):
            sys.exit(f"Build failed; see {logfile}")


def xctest(key, udid, only, env, logname):
    logfile = RAW / key / f"{logname}.log"
    if not xcodebuild("test-without-building", kind_of(key), f"platform={KINDS[kind_of(key)][1]},id={udid}", f"-only-testing:{only}",
                      logfile=logfile, env={**os.environ, **{f"TEST_RUNNER_{k}": v for k, v in env.items()}}):
        raise RuntimeError(f"{key}: {only} failed; see {logfile}")


def screenshots(key, udid):
    out = RAW / key / "screens"
    out.mkdir(parents=True, exist_ok=True)
    for f in out.glob("*.png"):
        f.unlink()
    *_, flow, lead = KINDS[kind_of(key)]
    tz = fresh_boot(key, udid, lead)
    log(f"{key}: screenshots ({tz})")
    xctest(key, udid, flow, {"HR_SHOT_DIR": str(out), "HR_TZ": tz}, "screenshots")
    log(f"{key}: {len(list(out.glob('*.png')))} screenshots")


class Recorder:
    """`simctl io recordVideo` in the background, started and stopped around one flow."""

    def __init__(self, udid, path, display):
        self.proc = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--force", *display, str(path)],
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.started = None
        self.ready = threading.Event()
        threading.Thread(target=self._watch, daemon=True).start()
        if not self.ready.wait(30):
            self.proc.kill()
            raise RuntimeError("recordVideo didn't start")

    def _watch(self):
        for line in self.proc.stdout:
            if "Recording started" in line and not self.ready.is_set():
                self.started = time.time()
                self.ready.set()

    def stop(self):
        self.proc.send_signal(signal.SIGINT)
        try:
            self.proc.wait(60)
        except subprocess.TimeoutExpired:
            self.proc.kill()


def previews(key, udid):
    spec = DEVICES[key]
    out = RAW / key / "previews"
    out.mkdir(parents=True, exist_ok=True)
    display = display_args(udid, spec["display"]) if "display" in spec else []
    for name in PREVIEWS:
        marks = out / f"{name}.marks"
        marks.unlink(missing_ok=True)
        tz = fresh_boot(key, udid, lead=55)
        display = display and display_args(udid, spec["display"]) or display
        log(f"{key}: preview {name} ({tz})")
        rec = Recorder(udid, out / f"{name}.mov", display)
        try:
            xctest(key, udid, f"HeadroomScreenshotUITests/PreviewTests/testPreview{name}",
                   {"HR_MARKS": str(marks), "HR_TZ": tz, "HR_SHOT_DIR": str(out)}, f"preview-{name}")
        finally:
            time.sleep(1)
            rec.stop()
        m = dict(line.split() for line in marks.read_text().splitlines() if line.strip())
        info = {"recordingStarted": rec.started, "start": float(m["start"]), "end": float(m["end"]), "landscape": "landscape" in spec}
        (out / f"{name}.json").write_text(json.dumps(info, indent=2))
        log(f"{key}: preview {name}: {info['end'] - info['start']:.1f} s")


def capture(key, do_shots, do_previews):
    udid, runtime = device_for(key)
    (RAW / key).mkdir(parents=True, exist_ok=True)
    log(f"{key}: {udid} on {runtime}")
    configure(udid)
    try:
        if do_shots:
            screenshots(key, udid)
        if do_previews and kind_of(key) == "ios":
            previews(key, udid)
    finally:
        shutdown(udid)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--only", help="comma-separated devices: " + ", ".join(DEVICES))
    for flag in ("--skip-build", "--no-screenshots", "--no-previews"):
        parser.add_argument(flag, action="store_true")
    parser.add_argument("--previews", help="comma-separated previews to record: " + ", ".join(PREVIEWS))
    args = parser.parse_args()
    keys = args.only.split(",") if args.only else list(DEVICES)
    if args.previews:
        PREVIEWS[:] = [p for p in PREVIEWS if p in args.previews.split(",")]
    for k in keys:
        if k not in DEVICES:
            sys.exit(f"Unknown device {k}")
    BUILD.mkdir(parents=True, exist_ok=True)
    # The phones and the iPad run side by side, then the watches.
    groups = {kind: group for kind in KINDS if (group := [k for k in keys if kind_of(k) == kind])}
    if not args.skip_build:
        build(groups)
    failures = []
    for group in groups.values():
        with ThreadPoolExecutor(len(group)) as pool:
            futures = {k: pool.submit(capture, k, not args.no_screenshots, not args.no_previews) for k in group}
            for k, f in futures.items():
                try:
                    f.result()
                except Exception as e:  # keep the other devices' captures
                    failures.append(f"{k}: {e}")
    if failures:
        sys.exit("Some captures failed:\n  " + "\n  ".join(failures))
    log(f"Raw captures are in {RAW.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
