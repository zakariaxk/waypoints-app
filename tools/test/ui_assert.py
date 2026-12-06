#!/usr/bin/env python3
"""Asserts one screen's accessibility tree (.build/ui-shots/<name>.json) against tools/test/screens/*.json.

Spec keys per screen (all optional):
  open      debug route if it differs from the name, e.g. "feed/empty"
  args      extra launch arguments
  expect    strings that must each match some element's label, value, or identifier (substring)
  absent    strings no element may contain
  buttons   minimum number of buttons
  min       minimum number of elements (default 3)
Global rules for every screen (PLAN 9.11, 9.10, 9.12, PRD 2.1 rule 8):
  the app is still running; every button has a label; no banned copy, exclamation marks,
  unformatted format specifiers, raw localization keys, or placeholder people/cars.
"""
import glob, json, os, re, sys

name, alive = sys.argv[1], sys.argv[2] == "1"
spec = {k: v for f in glob.glob("tools/test/screens/*.json") for k, v in json.load(open(f)).items()}[name]
path = f".build/ui-shots/{name}.json"
problems = []
if not alive:
    problems.append("app is not running (crashed)")
els = json.load(open(path))["elements"] if os.path.exists(path) else []
if not os.path.exists(path):
    problems.append("no accessibility dump (app hung or crashed before it settled)")

def text(e):
    return " ".join([e["label"], e["value"], e["id"]])

BANNED = ["Welcome back", "Get started", "Oops", "Something went wrong", "Seamless", "Unlock", "Level up",
          "Let's go", "Awesome", "John Doe", "Jane Doe", "Car 1", "Lorem", "TODO", "placeholder"]
if os.path.exists(path) and len(els) < spec.get("min", 3):
    problems.append(f"only {len(els)} elements")
if els:
    buttons = [e for e in els if "button" in e["traits"]]
    if len(buttons) < spec.get("buttons", 0):
        problems.append(f"{len(buttons)} buttons, expected at least {spec['buttons']}")
    for e in buttons:
        if not (e["label"].strip() or e["id"].strip()):
            problems.append(f"unlabelled button at {e['frame']}")
    for e in els:
        # MapKit's points of interest carry real place names ("Going, Going, Gone!"), not our copy.
        if e["id"] == "VKPointFeature":
            continue
        t = e["label"] + " " + e["value"]
        for b in BANNED:
            if re.search(r"\b" + re.escape(b) + r"\b", t, re.I):
                problems.append(f"banned copy {b!r} in {t!r}")
        if "!" in t and not re.search(r"!\=|\w!\w", t):
            problems.append(f"exclamation mark in {t!r}")
        if re.search(r"%(\d\$)?(@|lld|ld|d|f|\.\d+f)", t):
            problems.append(f"unformatted specifier in {t!r}")
        if re.fullmatch(r"[a-z]+(\.[a-z_]+){2,}", e["label"]):
            problems.append(f"raw key {e['label']!r}")
    for want in spec.get("expect", []):
        if not any(want.lower() in text(e).lower() for e in els):
            problems.append(f"missing {want!r}")
    for bad in spec.get("absent", []):
        if any(bad.lower() in text(e).lower() for e in els):
            problems.append(f"unexpected {bad!r}")
if problems:
    print(f"FAIL {name}: " + "; ".join(sorted(set(problems))[:12]))
    sys.exit(1)
print(f"PASS {name} ({len(els)} elements)")
