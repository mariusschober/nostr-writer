#!/usr/bin/env python3
"""Inspect the actual ordinary built app, rejecting UI-test instrumentation."""
import argparse
import hashlib
import json
import plistlib
import re
from pathlib import Path
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
parser.add_argument("--development-team", help="Verify an owner-signed Debug build for this explicit team")
parser.add_argument("--release-team", help="Verify a Developer ID release for this explicit team")
args = parser.parse_args()
team = args.release_team or args.development_team
if args.release_team and args.development_team:
    raise SystemExit("FAIL: choose either a development or a release inspection")
if team and not re.fullmatch(r"[A-Z0-9]{10}", team):
    raise SystemExit("FAIL: supply the actual 10-character Apple Developer team identifier")
app = args.app.resolve()
binary = app / "Contents/MacOS/NostrWriter"
def run(*args):
    return subprocess.run(args, check=True, capture_output=True)

entitlements = plistlib.loads(run("codesign", "-d", "--entitlements", "-", "--xml", str(app)).stdout)
required = {"com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-write", "com.apple.security.files.bookmarks.app-scope", "com.apple.security.network.client"}
# On-device dictation needs the audio-input capability. It is allowlisted but
# not required, so an ordinary ad-hoc build still inspects cleanly. Printing
# the preview needs the print capability inside the sandbox, and reading the
# code on a recovery sheet needs the camera.
allowed = required | {"com.apple.security.get-task-allow", "com.apple.security.device.audio-input",
                      "com.apple.security.device.camera", "com.apple.security.print"}
if args.release_team:
    # A debugger must not be able to attach to what people install.
    allowed -= {"com.apple.security.get-task-allow"}
if team:
    allowed |= {"com.apple.application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups"}
    bundle_id = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
    app_id = entitlements.get("com.apple.application-identifier", "")
    prefix, separator, suffix = app_id.partition(".")
    if (bundle_id != ("com.mariusschober.nostrwriter" if args.release_team else "com.mariusschober.nostrwriter.development") or not separator
            or not re.fullmatch(r"[A-Z0-9]{10}", prefix) or suffix != bundle_id
            or entitlements.get("keychain-access-groups") != [app_id]
            or entitlements.get("com.apple.developer.team-identifier", team) != team):
        raise SystemExit("FAIL: unresolved/wrong identity or broader-than-required Keychain access")
if set(entitlements) - allowed or not all(entitlements.get(key) is True for key in required):
    raise SystemExit("FAIL: missing required entitlement or forbidden/test-only entitlement present")
signature = run("codesign", "-dvvv", str(app)).stderr.decode()
if team:
    if not re.search(r"^TeamIdentifier=" + re.escape(team) + r"$", signature, re.MULTILINE):
        raise SystemExit("FAIL: actual signing certificate does not belong to the selected team")
    authority = "Developer ID Application" if args.release_team else "Apple Development"
    if not re.search("^Authority=" + authority + ":", signature, re.MULTILINE):
        raise SystemExit("FAIL: an " + authority + " certificate is required")
if "runtime)" not in signature:
    raise SystemExit("FAIL: actual signature does not enable hardened runtime")
run("codesign", "--verify", "--deep", "--strict", str(app))
architectures = run("xcrun", "lipo", "-archs", str(binary)).stdout.decode().split()
if set(architectures) != {"arm64", "x86_64"}:
    raise SystemExit("FAIL: app does not contain both required architectures")
load_commands = run("xcrun", "vtool", "-show-build", str(binary)).stdout.decode()
minimums = re.findall(r"\bminos\s+(\S+)", load_commands)
if len(minimums) != 2 or any(value != "14.0" for value in minimums):
    raise SystemExit("FAIL: actual deployment load commands do not target macOS 14.0")
print(json.dumps({
    "status": "PASS", "scope": ("Developer ID release build; notarization is checked separately" if args.release_team else "Owner-signed development build; real Keychain runtime not yet verified; not Developer ID or notarization"
                               if args.development_team else "Ordinary ad-hoc local build; not Developer ID or notarization"),
    "app": str(app), "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
    "architectures": architectures, "entitlements": entitlements,
    "minimum_os_versions": minimums, "load_commands": load_commands,
    "signature": signature, "strict_signature_verification": "PASS"
}, indent=2))
