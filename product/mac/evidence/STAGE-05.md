# Stage 05 evidence: preview and export

Status: **BLOCKED**. Everything is built. One look at the Word files in Word and Pages is missing.

Tested commit `b52af92` on the owner's MacBook Pro (MacBookPro18,1, Apple M1 Pro, 16 GB), macOS 27.3.1 (26C91), Xcode 27.3, on 2026-12-23. The tests that click through the app on commit `fa0ddbf` all passed in a [hosted run](https://github.com/mariusschober/nostr-writer/actions/runs/51275568996) on macOS 26. On macOS 27, 7 of 9 passed on commit `d42b485`, which differs from the tested commit only in tests and in debug code for them. The other 2 stopped at faults in the tests themselves: one resized the window but let go 2 to 3 points too early, and in the other the test runner crashed before it could take a picture. Both are corrected but have not run again yet. Texts and keys are synthetic.

| Criterion | Status | What was observed | Still open |
| --- | --- | --- | --- |
| M30 | PASS | One parsed document feeds the preview, PDF and Word. Unsafe links lose their address, raw HTML is printed and remote pictures are never fetched. Tests: `testTortureFixtureKeepsItsMeaning`, `testOnlySafeLinksStayClickable`, `testRawHTMLIsKeptAsText`, `testEveryPartIsWellFormedAndNothingIsLost`, `testScrambledMarkdownAlwaysGivesValidWordFiles`. | – |
| M31 | PASS | All 11 pages of the torture fixture (Editorial and Manuscript, A4 and Letter) were rendered and looked at one by one; see the inspection log below. Tests: `testEveryTemplateAndPaperKeepsTextLinksOutlineAndMargins`, `testLongTablesRepeatTheirHeaderAndKeepEveryRow`, `testLongFootnotesContinueAndStayInOrder`, `testHeadingsStayWithTheirText`. | – |
| M32 | BLOCKED | Every part of the Word file is well-formed, the same input gives the same file, and LibreOffice opens both templates with headings, lists, table, footnotes and pictures intact. Tests: `testEveryPartIsWellFormedAndNothingIsLost`, `testSameInputGivesTheSameFile`. | Opening and editing in Microsoft Word and in Pages. |
| M33 | PASS | The preview follows the text, can be cancelled without leaving files, and a failed export keeps the old file. Tests: `testPreviewFollowsTheTextAndRemembersItsSettings`, `testCancelledPreviewLeavesNothingBehind`, `testFailedExportKeepsTheOldFile`, `testABookSizedTextIsFastAndCanBeCancelled`, `testPreviewShowsPagesAndReturnsToWriting`. | – |
| M34 | PASS | Archives restore text and pictures byte for byte, contain only listed files and leave history out unless asked. 3,000 damaged archives neither crash the app nor open as something else. That test first found a crash in the ZIP library, which the app no longer uses for reading. Tests: `testRoundTripKeepsEveryByte`, `testArchiveHoldsOnlyWhatItSays`, `testUnsafeArchivesAreRefused`, `testDecompressionBombsAreRefused`, `testDamagedArchivesNeverOpenAsSomethingElse`, `testPrivateHistoryNeedsItsOwnKey`, `testRestoringAnArchiveNeverTouchesAnExistingFolder`. | – |
| M35 | PASS | In the scope the owner chose: the writing record names the exact source it belongs to and says that it does not describe a PDF or Word file, nor who wrote the text. Tests: `testSignatureCoversExactlyTheDataInTheFile`, `testForgedOrMissingRecordsNeverRaiseTheTypedShare`, `testADamagedRecordNeverKeepsItsSignature`. | – |

## What is still needed

- Open the two Word files from the test run in Microsoft Word and in Pages.

## Page inspection

Every page of [the fixture](../../../mac/fixtures/export-torture.md) was rendered from the PDFs of the test run and read.

| File | Pages | Seen |
| --- | --- | --- |
| [Editorial, A4](stage-05/editorial-a4.jpg) | 2 | Six heading levels, nested lists, quotations, code that wraps, table, footnotes at the foot, Greek, Russian, Japanese, Korean, Hindi, Arabic and Hebrew in the right direction |
| [Editorial, Letter](stage-05/editorial-letter.jpg) | 3 | The same; the last two blocks move to page 3 whole |
| [Manuscript, A4](stage-05/manuscript-a4.jpg) | 3 | The same in Menlo; a quotation continues over the page with its line |
| [Manuscript, Letter](stage-05/manuscript-letter.jpg) | 3 | The same; footnotes stay on the page that mentions them |

No line is cut off, no heading stands alone at the foot of a page and every script has its letters.
