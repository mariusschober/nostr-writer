# What the Mac app does today

The frozen [README](README.md) describes the plan; this page describes the app as built.

A native writing app for macOS 14 and later. It opens to an empty page, needs no account and keeps ordinary Markdown files where you put them.

- **Write:** live Markdown typography over exact plain text, encrypted recovery, optional local writing history.
- **Focus:** a gentle session that hides everything else, or a locked one with a time or word goal. Ending a locked session early always takes ten seconds, never more. Four sounds are computed on the Mac.
- **Export:** page preview, PDF, Word, printing, document archives.
- **Show how a text came about:** a writing record lists what was typed, pasted, dictated and revised. It can be signed. It does not claim that a human wrote the text.
- **Publish:** articles and short posts on Nostr, encrypted drafts on your relays, an outbox that keeps trying.

## Work on it

Open `NostrWriter.xcodeproj` with the shared NostrWriter scheme. The project file is generated from `project.yml` with XcodeGen.

| Folder | Holds |
|---|---|
| `NostrWriter` | The app: documents, editor, focus, Nostr screens |
| `Packages/WriterFoundation` | Text, revisions, focus rules, sounds |
| `Packages/WriterStorage` | Encrypted recovery and history |
| `Packages/WriterExport` | Markdown reading, PDF, Word, archives |
| `Packages/WriterNostr` | Keys, events, relays, encryption |

`scripts/check.sh` checks the frozen inputs, `scripts/build.sh` builds, `scripts/test.sh` runs every test and `scripts/release.sh` signs, notarizes and packages a release with the owner's own Apple account. See the [development guide](DEVELOPMENT.md).

[DESIGN.md](DESIGN.md) says how the app looks, moves and behaves. The [product contracts](../product/mac/README.md) say what the app has to do and the [evidence](../product/mac/evidence/INDEX.md) says what has been observed.
