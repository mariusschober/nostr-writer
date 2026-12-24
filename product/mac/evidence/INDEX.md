# Evidence for the built app

The [README](README.md) here is frozen and describes September; this page is current.

[STATUS-1.0.json](STATUS-1.0.json) lists all 60 application criteria with their current status.

| Stage | Covers | Ledger |
| --- | --- | --- |
| 01–02 | Foundation and storage, accepted | [01](STAGE-01.md), [02](STAGE-02.md) |
| 03 | Editor, assistance, local history | [03](STAGE-03.md) |
| 04 | Proof protocol, replaced in 1.0 by the honest writing record | [04](STAGE-04.md) |
| 05 | Preview and export | [05](STAGE-05.md) |
| 06 | Nostr | [06](STAGE-06.md) |
| 07 | Focus sessions and sound | [07](STAGE-07.md) |
| 08 | Hardening and release | [08](STAGE-08.md) |

## The new page

The app is being rebuilt after [DESIGN.md](../../../mac/DESIGN.md). What has changed for a criterion since its ledger was written:

| Criterion | Since then | Observed |
| --- | --- | --- |
| M17 | A cause lives for one action. Own words stay own when they are pasted again or in another text. | Unit tests on the owner's Mac, 9003a85 |
| M21 | The last words before closing or quitting are recorded; the cost of an entry doesn't grow with the history. | Unit and package tests, 9003a85 |
| M36 | Identity keys are found in either Keychain. Tested with a stand-in; the real Keychain was not used. | Package tests, 9003a85 |
| M38 | Release builds accept only release addresses for relays. A relay that already has a post counts as accepted. | Package tests, 9003a85 |
| M43 | A draft looks at its relays before it writes, and goes on under its own address after a conflict. | Package tests, 9003a85 |

At 9003a85 all 130 storage, 63 Nostr and 73 app tests passed on the owner's Mac (three skipped themselves, two on damaged keys ran only on Linux). Tests that show windows were not run.

### The complete new app

At 323ddd6 on the owner's Mac: 175 app tests that show no window pass or skip themselves, some of them after a repair in a second run of their group; the packages for text, storage, Nostr and export pass. Copies on relays, publishing and sessions were tested against stand-ins. `release.sh --rehearse` made an app for Apple and Intel processors, 29 MB, and the strict check of its signature passed. Not run: tests with real clicks, `measure.sh`, VoiceOver by ear, public relays, a real iCloud Drive, a Developer ID signature.

### Any text at all

Tens of thousands of odd or damaged inputs, the same on every run: page commands and views (`BrokenTextTests`), events, keys, links, recovery sheets, pieces of a text and publishing (`DamagedInputTests`, `BrokenSyncTests`), Word files, archives and very deep nesting (`DamagedInputTests` of WriterExport). 100,000 times one Markdown sign takes at most about a second in a debug build. Observed on Linux at 1107af3; the export and Nostr tests also with the address sanitizer. Not run: the same on macOS, and the page itself with such files.

### An article, tag by tag

Compared with the protocol texts (NIP-01, 10, 22, 23, 27, 32, 84 and 92) on a test event, `PublishingTests`:

| Tag | What the app writes |
| --- | --- |
| `d` | The address of the article; the same for every revision |
| `title`, `summary`, `image` | Only when there is one |
| `published_at` | Seconds of the first publication as text; revisions keep it |
| `t` | One for each topic, in small letters |
| `p`, `q` | People and texts that the article names |
| `imeta` | One for each picture: `url`, `m`, `x`, `dim`, `alt` |
| `L`, `l` | The language, as ISO-639-1 |

Observed in package tests on Linux against stand-ins. Not run: other Nostr apps and public relays.

Each ledger names the commit it was observed on, what was checked and what is still open. BLOCKED means that something outside the code is missing: the owner's Mac, Apple account or permission. A row counts as passed only when its evidence exists; updating a summary reruns nothing.

[SBOM.json](SBOM.json) lists every component of the app with its licence. Historical Astra preparation reports are [PREPARATION.md](../PREPARATION.md) and [PREPARATION.json](../PREPARATION.json). Source-recovery evidence is in [docs/recovery](../../../docs/recovery/VERIFICATION.md).
