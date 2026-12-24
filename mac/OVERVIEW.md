# What the Mac app does today

The frozen [README](README.md) describes the plan; this page describes the app as built.

A native writing app for macOS 14 and later. It opens to an empty page, needs no account and keeps ordinary Markdown files where you put them.

- **Write:** one quiet page in Newsreader on three papers. The marks of Markdown stand in the margin or step back. The text saves itself; a crash costs at most the last second or two.
- **Read over:** the same page finds long sentences, empty words and echoes, compares versions, and keeps what you set aside.
- **Find:** ⌘O opens a text by any word in it, by a day or a command. Folders stay ordinary folders.
- **Several Macs:** encrypted copies on relays you choose, joined sentence by sentence, with a recovery sheet on paper. [How it works](SYNC-FORMAT.md).
- **Sessions:** a gentle one hides everything else, a locked one holds you to a time or a number of words. Ending it early takes ten seconds.
- **Publish:** the article as readers will see it, then signed with your own key and sent to your relays. Later revisions keep the address.
- **On paper:** PDF, print and Word in two forms, an article or a manuscript.
- **Show how a text came about:** a writing record lists what was typed, pasted, dictated and revised. It doesn't claim that a human wrote the text.

## Work on it

Open `NostrWriter.xcodeproj` with the shared NostrWriter scheme. The project file is generated from `project.yml` with XcodeGen.

| Folder | Holds |
|---|---|
| `NostrWriter` | The app: documents, editor, focus, Nostr screens |
| `Packages/WriterFoundation` | Text, sentences, what the keys do, merging, sessions, sounds |
| `Packages/WriterStorage` | The library, versions, encrypted history |
| `Packages/WriterExport` | Markdown reading, PDF, Word, archives |
| `Packages/WriterNostr` | Keys, events, relays, encryption, copies, articles |

`scripts/check.sh` checks the frozen inputs, `scripts/build.sh` builds, `scripts/test.sh` runs every test and `scripts/release.sh` signs, notarizes and packages a release with the owner's own Apple account. See the [development guide](DEVELOPMENT.md).

[DESIGN.md](DESIGN.md) says how the app looks, moves and behaves. The [product contracts](../product/mac/README.md) say what the app has to do and the [evidence](../product/mac/evidence/INDEX.md) says what has been observed.
