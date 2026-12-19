#!/usr/bin/env bash
set -euo pipefail

python3 - <<'PY'
import json
import re
import subprocess
import sys

raw = subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"],
    text=True,
)
data = json.loads(raw)
devices_by_runtime = data.get("devices", {})

candidates = []
pattern = re.compile(r"SimRuntime\.iOS-27(?:-(\d+))?$")

for runtime, devices in devices_by_runtime.items():
    match = pattern.search(runtime)
    if not match:
        continue
    minor = int(match.group(1)) if match.group(1) is not None else 0
    for dev in devices:
        if dev.get("isAvailable") and dev.get("name", "").startswith("iPhone"):
            candidates.append((minor, dev.get("name", ""), dev["udid"], runtime))

if not candidates:
    runtimes = sorted(devices_by_runtime.keys())
    print("ERROR: No available iPhone simulator found for iOS 27 runtime.", file=sys.stderr)
    print(f"Available runtimes: {runtimes}", file=sys.stderr)
    sys.exit(1)

candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
minor, name, udid, runtime = candidates[0]
print(f"Selected simulator: {name} ({runtime}) -> {udid}", file=sys.stderr)
print(udid)
PY
