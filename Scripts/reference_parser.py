#!/usr/bin/env python3
"""Reference parser for Headroom's log ingestion (parity check, PLAN §11 lane 1c).

Fully JSON-decodes every candidate line with the same normalization and dedupe rules as the
Swift ingestor, then prints token totals per provider / model / UTC day. Read-only: it never
writes into ~/.claude or ~/.codex.

Usage: reference_parser.py --cutoff <epoch-seconds> [--home DIR]
Compare with: HeadroomBench scan --cutoff <same epoch>
"""
import argparse
import collections
import datetime
import glob
import json
import os
import subprocess
import sys


def parse_ts(s):
    if not s:
        return None
    try:
        return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def decompress(path):
    try:
        from compression import zstd  # Python 3.14+
        with open(path, "rb") as f:
            return zstd.decompress(f.read())
    except ImportError:
        return subprocess.run(["zstd", "-dc", path], capture_output=True, check=True).stdout


def add(ledger, key, ts, path, provider, model, tokens):
    """key -> (ts, path, provider, model, tokens). Same file: last wins; across files the later
    timestamp wins and the larger path breaks ties."""
    old = ledger.get(key)
    if not old or old[1] == path or (ts, path) >= old[:2]:
        ledger[key] = (ts, path, provider, model or "unknown", tokens)


def counts(usage, *names):
    return [usage.get(name) or 0 for name in names]


def claude_tokens(u):
    inp, creation, read, out = counts(u, "input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens")
    cc = u.get("cache_creation")
    w5, w1 = creation, 0
    if isinstance(cc, dict) and ("ephemeral_5m_input_tokens" in cc or "ephemeral_1h_input_tokens" in cc):
        w5, w1 = (max(n, 0) for n in counts(cc, "ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"))
        w5 = max(w5, creation - w1)
    return [max(n, 0) for n in (inp, w5, w1, read, out)]


def codex_tokens(u):
    inp, cached, write, out = counts(u, "input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens")
    return [max(n, 0) for n in (inp - cached - write, write, 0, cached, out)]


def whole_lines(data):
    """Mirrors the tailer: a trailing partial line is not consumed."""
    return data[:data.rfind(b"\n") + 1].split(b"\n")


def scan_claude(path, ledger):
    with open(path, "rb") as f:
        lines = whole_lines(f.read())
    offset = 0
    for raw in lines:
        line_start, offset = offset, offset + len(raw) + 1
        if b'"usage":{' not in raw or b'"type":"assistant"' not in raw:
            continue
        try:
            d = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(d, dict) or d.get("type") != "assistant":
            continue
        m = d.get("message") or {}
        u, ts = m.get("usage"), parse_ts(d.get("timestamp"))
        if not isinstance(u, dict) or ts is None or not any(tokens := claude_tokens(u)):
            continue
        mid, rid = m.get("id"), d.get("requestId")
        key = f"@{path}:{line_start}" if mid is None else mid if rid is None else f"{mid}:{rid}"
        add(ledger, key, ts, path, "claude", m.get("model"), tokens)


def scan_codex(path, ledger):
    if path.endswith(".zst"):
        lines = decompress(path).split(b"\n")
    else:
        with open(path, "rb") as f:
            lines = whole_lines(f.read())
    logical = path.removesuffix(".zst")
    model = last_total = None
    saw_record = False
    legacy_keys = []
    for raw in lines:
        head = raw[:160]
        if not any(t in head for t in (b'"type":"token_usage_record"', b'"type":"event_msg"',
                                       b'"type":"session_meta"', b'"type":"turn_context"')):
            continue
        try:
            d = json.loads(raw)
        except ValueError:
            continue
        t, p, ts = d.get("type"), d.get("payload") or {}, parse_ts(d.get("timestamp"))
        if t == "turn_context":
            model = p.get("model") or model
        elif ts is None:
            continue
        elif t == "token_usage_record" and isinstance(p.get("usage"), dict):
            # A file with usage records is counted from those alone.
            saw_record = True
            for key in legacy_keys:
                ledger.pop(key, None)
            rid = p.get("response_id")
            add(ledger, f"R@{logical}:{ts}" if rid is None else f"R:{rid}", ts, logical, "codex", model, codex_tokens(p["usage"]))
        elif t == "event_msg" and p.get("type") == "token_count" and isinstance(p.get("info"), dict) and not saw_record:
            total, last = p["info"].get("total_token_usage"), p["info"].get("last_token_usage")
            if isinstance(total, dict):
                total = counts(total, "input_tokens", "cached_input_tokens", "output_tokens", "total_tokens")
                if total == last_total:
                    continue
                last_total = total
            if isinstance(last, dict) and any(tokens := codex_tokens(last)):
                legacy_keys.append(f"L:{logical}#{len(legacy_keys)}")
                add(ledger, legacy_keys[-1], ts, logical, "codex", model, tokens)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cutoff", type=float, required=True)
    ap.add_argument("--home", default=os.path.expanduser("~"))
    args = ap.parse_args()

    def logs(*patterns):
        paths = (path for pattern in patterns for path in glob.glob(os.path.join(args.home, pattern), recursive=True))
        return sorted(path for path in paths if os.path.getmtime(path) >= args.cutoff)

    ledger = {}
    for path in logs(".claude/projects/**/*.jsonl"):
        scan_claude(path, ledger)
    for path in logs(*(f".codex/{folder}/**/*.jsonl{end}" for folder in ("sessions", "archived_sessions") for end in ("", ".zst"))):
        if not (path.endswith(".zst") and os.path.exists(path[:-4])):
            scan_codex(path, ledger)

    totals = collections.defaultdict(lambda: [0] * 6)
    for ts, _path, provider, model, tokens in ledger.values():
        if ts >= args.cutoff:
            day = datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%d")
            for key in ((provider, model, day), (provider,)):
                totals[key] = [total + n for total, n in zip(totals[key], (*tokens, 1))]
    for key, row in sorted(totals.items()):
        if len(key) == 1:
            print("TOTAL", *key, *row, file=sys.stderr)
        else:
            print(*key, *row)


if __name__ == "__main__":
    main()
