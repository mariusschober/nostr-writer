#!/bin/bash
# Builds, signs, notarizes and packages the app for people without Xcode.
# Uses only the owner's own Xcode account and a notarization profile that is
# already in their keychain. It never asks for, prints or stores a password.
#
#   WRITER_DEVELOPMENT_TEAM=XXXXXXXXXX WRITER_NOTARY_PROFILE=name mac/scripts/release.sh
#
# The profile is made once with: xcrun notarytool store-credentials name
set -euo pipefail
if [[ ! "${WRITER_DEVELOPMENT_TEAM:-}" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Set WRITER_DEVELOPMENT_TEAM to your Apple Developer team identifier." >&2; exit 2
fi
if [[ -z "${WRITER_NOTARY_PROFILE:-}" ]]; then
  echo "Set WRITER_NOTARY_PROFILE to the name used with 'notarytool store-credentials'." >&2; exit 2
fi
source "$(dirname "$0")/environment.sh"
cd "$WRITER_MAC_ROOT/.."
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit or set aside local changes first: a release names one exact commit." >&2; exit 2
fi
mac/scripts/check.sh
out="$WRITER_MAC_ROOT/.build/Release"
[[ ! -e "$out" ]] || { echo "Move $out away first; earlier releases are not overwritten." >&2; exit 2; }
mkdir -p "$out"
archive="$out/NostrWriter.xcarchive"
"$DEVELOPER_DIR/usr/bin/xcodebuild" -project "$WRITER_MAC_ROOT/NostrWriter.xcodeproj" \
  -scheme NostrWriter -derivedDataPath "$out/DerivedData" -resolvePackageDependencies
python3 "$WRITER_MAC_ROOT/scripts/verify_build_plugin.py" "$out/DerivedData"
"$DEVELOPER_DIR/usr/bin/xcodebuild" -project "$WRITER_MAC_ROOT/NostrWriter.xcodeproj" \
  -scheme NostrWriter -configuration Release -derivedDataPath "$out/DerivedData" \
  -destination 'generic/platform=macOS' -archivePath "$archive" -skipPackagePluginValidation \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$WRITER_DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_IDENTITY="Apple Development" WRITER_APP_ENTITLEMENTS=NostrWriter/DeveloperSigning.entitlements archive
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$WRITER_DEVELOPMENT_TEAM</string>
</dict></plist>
PLIST
"$DEVELOPER_DIR/usr/bin/xcodebuild" -exportArchive -archivePath "$archive" \
  -exportPath "$out/App" -exportOptionsPlist "$out/export.plist" -allowProvisioningUpdates
app="$out/App/NostrWriter.app"
python3 "$WRITER_MAC_ROOT/scripts/inspect_app.py" "$app" --release-team "$WRITER_DEVELOPMENT_TEAM" > "$out/inspection.json"
"$WRITER_MAC_ROOT/scripts/scan_release.sh" "$app"

notarize() { xcrun notarytool submit "$1" --keychain-profile "$WRITER_NOTARY_PROFILE" --wait --output-format json | tee "$2"
  grep -q '"status" *: *"Accepted"' "$2" || { echo "Apple did not accept $1; see $2." >&2; exit 1; }; }

ditto -c -k --keepParent "$app" "$out/upload.zip"
notarize "$out/upload.zip" "$out/notarization-app.json"
xcrun stapler staple "$app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
image="$out/Nostr Writer $version.dmg"
mkdir "$out/Disk"
ditto "$app" "$out/Disk/Nostr Writer.app"
ln -s /Applications "$out/Disk/Applications"
hdiutil create -volname "Nostr Writer" -srcfolder "$out/Disk" -format ULFO -ov "$image"
identity="$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application:.*\)/\1/p' | head -1)"
codesign --sign "$identity" --timestamp "$image"
notarize "$image" "$out/notarization-dmg.json"
xcrun stapler staple "$image"
xcrun stapler validate "$app"; xcrun stapler validate "$image"
spctl --assess --type execute --verbose=2 "$app"
spctl --assess --type open --context context:primary-signature --verbose=2 "$image"
(cd "$out" && shasum -a 256 "$(basename "$image")" | tee checksum.txt)
echo "Release of commit $(git rev-parse HEAD) is ready: $image"
