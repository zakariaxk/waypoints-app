#!/usr/bin/env python3
"""Renames screenshots exported by `xcresulttool export attachments` to <attachment name>.png."""
import json, os, sys

out = sys.argv[1]
manifest = os.path.join(out, "manifest.json")
if not os.path.exists(manifest):
    sys.exit(0)
count = 0
for test in json.load(open(manifest)):
    for a in test.get("attachments", []):
        src = os.path.join(out, a["exportedFileName"])
        name = a.get("suggestedHumanReadableName", a["exportedFileName"]).split("_")[0]
        if os.path.exists(src) and src.endswith(".png"):
            os.replace(src, os.path.join(out, name + ".png"))
            count += 1
print(f"ui-shots: {count} screenshots in {out}")
