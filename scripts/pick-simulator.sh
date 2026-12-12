#!/usr/bin/env bash
# Prints the UDID of an available iPhone simulator on the newest installed iOS runtime.
set -euo pipefail
xcrun simctl list devices available --json | python3 -c '
import itertools, json, sys
devices = json.load(sys.stdin)["devices"]
def version(runtime):
    # Newer images append a device identifier, e.g. ".iOS-27-1-iPhone19".
    parts = runtime.partition(".iOS-")[2].split("-")
    return tuple(map(int, itertools.takewhile(str.isdecimal, parts)))
for runtime in sorted((r for r in devices if ".iOS-" in r), key=version, reverse=True):
    for device in devices[runtime]:
        if device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit(0)
sys.exit("no iPhone simulator available")
'
