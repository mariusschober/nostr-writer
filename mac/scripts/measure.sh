#!/bin/bash
# Measures the optimized app: typing and opening in a book of 100,000 words, and
# what the open app costs while nobody types. Numbers name the machine they
# were taken on.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
data="$WRITER_MAC_ROOT/.build/MeasureDerivedData"
echo "MEASURE machine=$(sysctl -n hw.model) chip=$(sysctl -n machdep.cpu.brand_string) memoryGB=$(($(sysctl -n hw.memsize) / 1073741824)) macOS=$(sw_vers -productVersion)"
performance() {
  "$DEVELOPER_DIR/usr/bin/xcodebuild" -project "$WRITER_MAC_ROOT/NostrWriter.xcodeproj" \
    -scheme NostrWriter -configuration Release -derivedDataPath "$data" -destination 'platform=macOS' \
    -skipPackagePluginValidation ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES CODE_SIGN_IDENTITY=- \
    -only-testing:NostrWriterTests/PerformanceTests "$1"
}
# First a watched run, which shows where a pause comes from, then the one that counts.
sample="$WRITER_MAC_ROOT/.build/pause.txt"; rm -f "$sample"
TEST_RUNNER_NW_SAMPLE_OUT="$sample" performance test
if [[ -f "$sample" ]]; then
  # What the test itself spent at least 20 ms on, without the lines above it.
  awk '/Call graph/ { on = 1; next } /Total number/ { on = 0 } !on || !NF { next }
    { line = $0; gsub(/^[ +!:|]*/, ""); depth = length(line) - length($0) }
    / PerformanceTests\.test/ { top = depth; inside = 1; next }
    inside && depth <= top { inside = 0 }
    inside && $1 >= 20 && ++n <= 400 { sub(/ +\[0x.*/, ""); printf "SAMPLE %d %s\n", depth - top, substr($0, 1, 200) }' "$sample"
fi
performance test-without-building

app="$data/Build/Products/Release/NostrWriter.app"
"$WRITER_MAC_ROOT/scripts/scan_release.sh" "$app"
"$app/Contents/MacOS/NostrWriter" -recordingChoice off -ApplePersistenceIgnoreState YES &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
# Processor time so far, in hundredths of a second.
used() { ps -o cputime= -p "$pid" | awk -F'[:.]' '{ total = 0; for (i = 1; i < NF; i++) total = total * 60 + $i; print total * 100 + $NF }'; }
sleep 20
before=$(used); sleep 60; after=$(used)
echo "MEASURE idleSeconds=60 idleCPUPercent=$(awk "BEGIN { print ($after - $before) / 60 }") residentMB=$(($(ps -o rss= -p "$pid") / 1024))"
awk "BEGIN { exit !(($after - $before) / 60 < 1) }" || { echo "FAIL: the idle app uses more than 1% of one core" >&2; exit 1; }
