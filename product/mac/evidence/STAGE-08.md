# Stage 08 evidence: hardening and release

Status: **BLOCKED**. The app is hardened, measured and documented. It has not been signed or released.

Tested commit `b52af92` on the owner's MacBook Pro (MacBookPro18,1, Apple M1 Pro, 16 GB), macOS 27.3.1 (26C91), Xcode 27.3, on 2026-12-23. The tests that click through the app on commit `fa0ddbf` all passed in a [hosted run](https://github.com/mariusschober/nostr-writer/actions/runs/51275568996) on macOS 26. On this commit, on macOS 27 with two displays, 4 of 9 passed. The 5 in `ShellUITests` failed: the tests looked for the settings tabs under their old type, and taking pictures of single windows failed, probably because they stood on the second display. The tests are corrected but have not run again yet. Texts and keys are synthetic.

| Criterion | Status | What was observed | Still open |
| --- | --- | --- | --- |
| M52 | BLOCKED | Not every criterion has passed on one release commit yet. | The rows marked BLOCKED. |
| M53 | BLOCKED | Every screen was photographed in the real app and looked at: the page in light, dark, wide and narrow, consent, preview, help, erase dialog, focus, settings, all Nostr sheets, outbox and Quick Post. Apple's accessibility audit finds no control without a name on the page, in focus setup, settings and help. Text has a contrast of at least 4.8 to 1 in both appearances. Motion stops with Reduce Motion. Tests: `testShellAppearanceAndWindowSizes`, `testAccessibilityAudit`, `testTypewriterScrollPlanHonoursReduceMotionWithoutMovingText`. | The five window tests in ShellUITests on macOS 27, and a walk through every screen with VoiceOver. |
| M54 | PASS | The optimized app opens 101,192 words in 0.75 s (limit 3 s). 95% of keys are drawn within 27 ms at the start, 15 ms in the middle and 15 ms at the end (limit 50 ms), measured while other programs kept the Mac busy. One key took 206 ms; it did not come back in a second run. Idle use is 0.07% of one core over 60 s (limit 1%), with 112 MB of memory, measured on a second copy of the same release build under its own bundle identifier. Tests: `testABookOpensAndTypesWithoutWaiting`, `mac/scripts/measure.sh`. | – |
| M55 | PASS | Thread and Address Sanitizer pass for the storage package on the Mac and for the text, export and Nostr packages on Linux. Damaged Markdown, archives, events, links, ciphertexts and signed records are fed to every importer in each test run. Three serious defects were found and fixed: typing inside a text moved the caret to the end of the paragraph, a damaged archive could stop the app, and Apple's Markdown library read past its own memory for odd footnote signs. No known problem loses text, leaks a key or claims a proof. Tests: `testTheCaretStaysWhereTheAuthorWrites`, `testDamagedArchivesNeverOpenAsSomethingElse`, `testOddFootnoteSignsStayWhatTheyAre`, `testDamagedEventsAreNeverAcceptedAsSomethingElse`, `testDamagedKeysLinksAndCiphertextsAreRefused`, `testADamagedRecordNeverKeepsItsSignature`, `testNoSecretReachesDisk`, `testFaultAfterCommitLeavesTheRevisionDurableAndRecoverable`. | – |
| M56 | BLOCKED | The app builds for Apple silicon and Intel and runs on macOS 26.7.3 and 27.3.1, both on Apple silicon. Tests: `mac/scripts/build.sh`, `mac/scripts/launch_elsewhere.sh`. | macOS 14, the oldest version the app allows, macOS 15, and any Intel Mac. |
| M57 | BLOCKED | `mac/scripts/release.sh` signs, notarizes, staples and packages the app. Tests: `mac/scripts/release.sh`. | A Developer ID certificate and notarization with the owner's Apple account, then an installation on a clean Mac. |
| M58 | PASS | The released app contains no test relay, test key store, font file or sound file. Every dependency has its licence in the About window and in the component list. Tests: `mac/scripts/scan_release.sh`, `mac/scripts/notices.py --check`, `SBOM.json`. | – |
| M59 | PASS | The help describes files, recovery, focus and its way out, export, history, the writing record and its limits, keys, drafts, moving, erasing and updates. It was compared with the app. Tests: `testHelpIsCompleteAndSearchable`, `testHelpAndPrivacySettings`, `testErasingKeepsNostrUnlessAsked`. | – |
| M60 | BLOCKED | The report is written when a signed release exists. | The signed release, its checksums and the owner's permission to publish it. |

## What is still needed

- A Developer ID certificate and a notarytool profile in the owner's Keychain.
- A Mac with macOS 14, and one with an Intel processor.
- The open rows of stages 03 and 05 to 07.
