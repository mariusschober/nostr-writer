#!/bin/bash
# Opens an already built app on another Mac or macOS version and checks that it
# starts, shows a window and stays open.
#   launch_elsewhere.sh path/to/NostrWriter.app picture.png
set -euo pipefail
app="$1"; picture="$2"
echo "LAUNCH machine=$(sysctl -n hw.model) processor=$(uname -m) macOS=$(sw_vers -productVersion)"
codesign --force --sign - --options runtime "$app"
"$app/Contents/MacOS/NostrWriter" -recordingChoice off -ApplePersistenceIgnoreState YES &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
sleep 15
kill -0 "$pid" || { echo "FAIL: the app did not stay open" >&2; exit 1; }
screencapture -x "$picture"
windows=$(swift - "$pid" <<'SWIFT'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
print(list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }.count)
SWIFT
)
echo "LAUNCH windows=$windows"
[[ "$windows" -ge 1 ]] || { echo "FAIL: the app shows no window" >&2; exit 1; }
