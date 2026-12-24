#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/environment.sh"
# Xcode injects additional test-manager entitlements while UI testing. Never
# overwrite the ordinary built app with that test-instrumented product.
WRITER_DERIVED_DATA="${WRITER_TEST_DERIVED_DATA:-$WRITER_MAC_ROOT/.build/NativeTestDerivedData}"
"$DEVELOPER_DIR/usr/bin/xcodebuild" -project "$WRITER_MAC_ROOT/NostrWriter.xcodeproj" \
  -scheme NostrWriter -derivedDataPath "$WRITER_DERIVED_DATA" -resolvePackageDependencies
python3 "$WRITER_MAC_ROOT/scripts/verify_build_plugin.py" "$WRITER_DERIVED_DATA"
mkdir -p "$WRITER_MAC_ROOT/.build/TestTools"
export NW_COORDINATED_WRITER="$WRITER_MAC_ROOT/.build/TestTools/coordinated-writer"
# A directly invoked swiftc has no SDK and can't find the standard library on a
# clean machine; xcrun supplies the one that belongs to DEVELOPER_DIR.
xcrun --sdk macosx swiftc \
  "$WRITER_MAC_ROOT/Packages/WriterStorage/Tools/coordinated_writer.swift" -o "$NW_COORDINATED_WRITER"
export TEST_RUNNER_NW_COORDINATED_WRITER="$NW_COORDINATED_WRITER"
# The export tests leave their PDF and Word files here for inspection.
export NW_EXPORT_OUT="$WRITER_MAC_ROOT/.build/Exports"
mkdir -p "$NW_EXPORT_OUT"
# Every part runs even after a failure, so one run tells everything.
status=0
python3 "$WRITER_MAC_ROOT/scripts/words.py" || status=1
for package in "$WRITER_MAC_ROOT"/Packages/*; do
  [[ -f "$package/Package.swift" ]] || continue
  if [[ -d "$package/Tests" ]]; then
    xcrun --sdk macosx swift test \
      --package-path "$package" --scratch-path "$WRITER_MAC_ROOT/.build/$(basename "$package")" || status=1
  else
    xcrun --sdk macosx swift build \
      --package-path "$package" --scratch-path "$WRITER_MAC_ROOT/.build/$(basename "$package")" || status=1
  fi
done
"$DEVELOPER_DIR/usr/bin/xcodebuild" -project "$WRITER_MAC_ROOT/NostrWriter.xcodeproj" \
  -scheme NostrWriter -configuration Debug -derivedDataPath "$WRITER_DERIVED_DATA" \
  -destination 'platform=macOS' -skipPackagePluginValidation \
  ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES test "$@" || status=1
exit $status
