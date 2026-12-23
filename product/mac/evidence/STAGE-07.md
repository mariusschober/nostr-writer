# Stage 07 evidence: focus sessions and sound

Status: **BLOCKED**. Everything is built. What is left can only be seen and heard on a real Mac.

Tested commit `b52af92` on the owner's MacBook Pro (MacBookPro18,1, Apple M1 Pro, 16 GB), macOS 27.3.1 (26C91), Xcode 27.3, on 2026-12-23. The tests that click through the app on commit `fa0ddbf` all passed in a [hosted run](https://github.com/mariusschober/nostr-writer/actions/runs/51275568996) on macOS 26. On macOS 27, 7 of 9 passed on commit `d42b485`, which differs from the tested commit only in tests and in debug code for them. The other 2 stopped at faults in the tests themselves: one resized the window but let go 2 to 3 points too early, and in the other the test runner crashed before it could take a picture. Both are corrected but have not run again yet. Texts and keys are synthetic.

| Criterion | Status | What was observed | Still open |
| --- | --- | --- | --- |
| M46 | PASS | Only continuous time in the app counts, only newly typed words count, and undo never earns twice. Tests: `testTimedSessionCountsOnlyTimeSpentWriting`, `testWordGoalCountsTypedWordsOnlyAndRefusesText`, `testOnlyTypedWordsCount`, `testUndoNeverEarnsTwice`, `testAWakeTickAfterASuspendedTickDoesNotCountTheGap`. | – |
| M47 | PASS | Paste, drop, Services, completion, dictation and replacing in bulk are refused in a locked session. Typing, input methods, undo and deleting keep working. Tests: `testEveryRouteForTextFromOutside`, `testFullClipboardBlockLeavesTheClipboardAlone`, `testInputPolicyRefusesExternalInsertionLocally`, `testInputMethodReplacingTheWholeTextMarksOnlyTheChange`. | – |
| M48 | BLOCKED | The lock uses only public presentation options, covers the screen in a real session and gives everything back exactly. The setup says what a lock cannot stop. Tests: `testRealPresentationIsRestoredExactly`, `testLockedSessionStartsAndEndsSafely`, `testARefusingMacStartsNothing`. | Several displays, Spaces and Stage Manager, which the test Mac does not have. |
| M49 | BLOCKED | The way out is always visible, works from the keyboard and takes ten seconds. A crash, sleep or a refusal by macOS always leaves the Mac unlocked. Tests: `testEndingEarlyTakesTenSecondsAndCanBeTakenBack`, `testALockNeverSurvivesACrash`, `testAnInterruptionUnlocksTheMacAndWaitsForTheAuthor`, `testClosingTheDocumentGivesTheMacBack`, `testLockedSessionStartsAndEndsSafely`. | The same way out with VoiceOver on. |
| M50 | BLOCKED | Rain, café, brown noise and tick are computed in the app, so no recording needs a licence. They have no clipping, no jump at the seam and steady loudness. Tests: `testEverySoundIsSafeSteadyAndSeamless`, `testTheSameSeedGivesTheSameSound`. | Listening, and changing the headphones during a session. |
| M51 | BLOCKED | A session never changes the text, claims nothing about authorship and asks for no permission. Tests: `testGentleSessionRestrictsNothingAndEndsAtOnce`, `testLockedSessionStartsAndEndsSafely`. | The same check on a build signed with the owner's Apple account. |

## What is still needed

- One locked session on a signed build with a second display and Stage Manager.
- The way out with VoiceOver.
- The four sounds by ear.
