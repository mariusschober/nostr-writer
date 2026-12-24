# Developing Nostr Writer

Open `mac/NostrWriter.xcodeproj` and use the shared NostrWriter scheme. The checked-in
project builds without a generator. Regenerate after changing `mac/project.yml` with
XcodeGen 2.46.0: `xcodegen generate --spec mac/project.yml`.

This guide consolidates the former `mac/docs/DEVELOPMENT.md` build/test guidance and
owner-signing instructions. Current acceptance is in the
[stage ledgers](../product/mac/evidence/INDEX.md), not in a build result.

## Build and check

Run `mac/scripts/build.sh`, `mac/scripts/test.sh`, and `mac/scripts/check.sh` from
the repository root. Set `DEVELOPER_DIR` only to an installed, compatible Xcode.
The build script produces an ad-hoc-signed development bundle with a separate
container, sandbox and hardened runtime. `CODE_SIGNING_ALLOWED=NO` is suitable for
compile-only CI; it does not verify a signed app's runtime entitlements.

Generated output and dependency checkouts were removed on 30 September 2026. A new
build recreates them and may need network access for the committed dependency pins.
To run the optional protocol suite, recreate `.venv-hwp` using
[the pinned verification instructions](../docs/VERIFICATION.md).

WriterFoundation provides tested contract helpers; WriterStorage implements local
storage, recovery and consented history; WriterExport reads Markdown and writes PDF,
Word and archives; WriterNostr holds keys, events, relays and encryption. All but
WriterStorage also build and test on Linux with `swift test`. WriterHWP is still a
scaffold: 1.0 ships an honest writing record in place of the HWP proof. `hwp-verify`
exits with unsupported status 69, and production HWP approvals remain empty.

Native unit tests compile implementation sources into a standalone XCTest bundle,
excluding the executable entry point. UI tests exercise the app. Runtime tests build
for the host architecture; `build.sh` separately builds both distribution architectures.
Debug disables Xcode's optional debug dylib so the ad-hoc executable retains hardened
runtime without a library-validation exception. The non-shipping UI test runner alone
disables hardened runtime so Apple's runner can load its ad-hoc test bundle.

Xcode injects temporary test-manager entitlements into the app under UI test. `test.sh`
isolates those products under `mac/.build/NativeTestDerivedData`; `build.sh` produces
the ordinary app under `mac/DerivedData`. Inspect and launch the ordinary product for
manual acceptance. Test instrumentation is not a distribution artifact. Tests use
synthetic text and development/test identifiers, not user documents or real keys.

## Signing

The app needs no provisioning profile, no registered application identifier and no
Keychain group. Any certificate will do, also none ("sign to run locally"); the keys lie
in the login Keychain and belong to the certificate that signed the app. To try the
optimized app as people get it, except for Apple's check, run
`WRITER_DEVELOPMENT_TEAM=<team> mac/scripts/release.sh --rehearse`. It signs with an
existing Apple Development certificate, inspects the result and sends nothing anywhere.

## CI and release

The tests run on the owner's Mac with `mac/scripts/test.sh` and `mac/scripts/measure.sh`.
The checked-in native workflow is an optional second look, started by hand. It uses a
`macos-26` runner and an explicit Xcode 26.6 path.
It builds both architectures, runs every test, measures the optimized app
(`scripts/measure.sh`), checks that a release carries nothing from the tests
(`scripts/scan_release.sh`) and opens the built app on an Intel Mac with macOS 15
(`scripts/launch_elsewhere.sh`).
Its [runner inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md)
is a reference; inspect actual availability before changing the workflow. CI has read-only
repository permissions and no signing credentials. Release signing/notarization belongs
to the owner-controlled Stage 08 process.

`scripts/release.sh` archives, signs, notarizes, staples and packages the app on the
owner's Mac. It needs a Developer ID Application certificate in the Keychain, a
notarytool profile made with `xcrun notarytool store-credentials`, and two variables:
`WRITER_DEVELOPMENT_TEAM` (the team identifier) and `WRITER_NOTARY_PROFILE` (the
profile's name). The build number is the number of commits.

`scripts/words.py` reads every sentence the app can say and fails on straight quotes,
exclamation marks and words of machines. `--list` prints them all for reading.

The manual distribution workflow runs the same script and stops with an explanation when
the two variables are missing. It names the `macos-release` environment; the owner must configure required reviewers and
signing credentials before distribution. The repository does not establish that these
hosted protections already exist. Pull-request workflows reference no signing secrets.
