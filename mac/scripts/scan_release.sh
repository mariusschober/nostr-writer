#!/bin/bash
# Checks that a release build carries nothing that belongs to tests, no fonts but
# the ones named in ThirdParty/fonts.json, unchanged, and no sound file.
#   scan_release.sh path/to/NostrWriter.app
set -euo pipefail
app="$1"; failed=0
program="$app/Contents/MacOS/NostrWriter"
[[ -f "$program" ]] || { echo "FAIL: no app at $app" >&2; exit 1; }
for word in NW_TEST_ RehearsalTransport MemoryKeyStore; do
  if LC_ALL=C grep -q -a -F "$word" "$program"; then echo "FAIL: the release contains $word" >&2; failed=1; fi
done
files="$(find "$app" -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' -o -iname '*.woff*' -o -iname '*.wav' -o -iname '*.mp3' -o -iname '*.m4a' -o -iname '*.caf' -o -iname '*.aif*' -o -iname '*.pem' -o -iname '*.p8' -o -iname '*.p12' \))"
fonts="$(cd "$(dirname "$0")/.." && python3 -c 'import json; print("\n".join(digest + "  " + name for font in json.load(open("ThirdParty/fonts.json"))["fonts"] for name, digest in font["files"].items()))')"
(cd "$app/Contents/Resources/Fonts" && shasum -a 256 -c --quiet <<< "$fonts") || { echo "FAIL: a typeface is missing or changed" >&2; failed=1; }
while read -r _ name; do files="$(grep -v -x -F "$app/Contents/Resources/Fonts/$name" <<< "$files" || true)"; done <<< "$fonts"
if [[ -n "$files" ]]; then echo "FAIL: unexpected files: $files" >&2; failed=1; fi
echo "MEASURE releaseFiles=$(find "$app" -type f | wc -l | tr -d ' ') sizeMB=$(du -sm "$app" | cut -f1)"
exit "$failed"
