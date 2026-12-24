# How the texts lie on a relay

This page is for everybody who wants to read or bring back a library without the app. A reader is a day's work, and one exists:

    cd mac/Packages/WriterNostr
    swift run writer-restore <code> <relay> [more relays] <folder>

It needs a Mac, or a Linux whose libcurl was built with WebSockets. `NSEC=…` in the environment logs in with that key where a relay wants to know the author.

## One key, three uses

The sheet of paper holds 32 random bytes **S** as `nwlib1…`: bech32 with the prefix `nwlib`. The square beside it holds the code on the first line and one relay on each next line. S is never used itself. Three keys come out of it, each `HMAC-SHA256(key: S, message: label)`:

| Label | Use | For the example |
|---|---|---|
| `nostr-writer/sign/v1` | A secp256k1 secret that signs every event. If it isn't a valid one, `nostr-writer/sign/v1/1`. | `1aa8a098f0d26a3b7043a4e657b840bcc7b0fadd8dac936933f08cde654a50ab` |
| `nostr-writer/seal/v1` | The *conversation key* of NIP-44 version 2. It closes the words. | `6cd17a28b43169aa0be25c1f8cd8a12e91d2d0cbc7600c84bd719fae1f2f9555` |
| `nostr-writer/address/v1` | Makes the addresses. | `424e9f6255ae7e898b5a3b8fec69ebf0711e422ac7ea0b0edb8ea8e2cfbfd006` |

The example is S = SHA-256 of "Nostr Writer example library key", on paper `nwlib1pnce7df3cjggqaurhz8lrrevhprurcmqdv8rct2nxadqcxpspfdqzmtj4y`. Its public key is `78beaf1cffec42819a52268d253a716bd3978eafd07513f33e877263dfab17b4`.

The conversation key is not made from the public key, on purpose. The public key lies on relays for decades. Whoever works the signing secret out of it one day can still open nothing.

## The events

Kind 30078 (NIP-78), signed with the first key, one tag: `d` = hex of `HMAC-SHA256(address key, "<what>|<text>|<mac>|<part>")`. The content is NIP-44 version 2, closed with the seal key. Inside is JSON in UTF-8 of at most 40,960 bytes, because many relays keep no content above 65,535 bytes and don't say so.

| what | text | mac | part |
|---|---|---|---|
| `text` | number of the text | name of the Mac | `head` |
| `piece` | number of the text | name of the Mac | `1`, `2`, … |
| `mac` | empty | name of the Mac | `card` |
| `test` | empty | random | `1` |

The number of a text is a UUID in capitals. The name of a Mac is random. Whoever reads an event works its address out again from what stands inside and drops it if the two differ.

**`text`**, the head of one version:

    { "v": 1, "what": "text", "id": "…", "mac": "…", "clock": { "<mac>": 7 }, "name": "Essays/On light.md",
      "saved": 1766500000, "trash": true, "gone": true, "side": { … }, "places": [ … ],
      "text": "…"   or   "pieces": [[1, "<sha256>"], [4, "<sha256>"]],
      "sides": [[5, "<sha256>"]] }

`trash`, `gone`, `side`, `places` and `sides` may be missing. `name` is a path inside the library: no `..`, no part that begins with a point, at most 1,024 bytes, ending in `.md`, `.markdown`, `.mdown`, `.txt` or `.text`. With `pieces` the text is their words, one after the other; the hash is that of the words. A head whose pieces aren't all there with the right hash doesn't exist yet. `sides` holds `side` and `places` as one JSON text in pieces, where they are too long for the head. `gone` means: thirty days in the Trash are over, and nothing of the text is left.

**`piece`**: `{ "v": 1, "what": "piece", "id": "…", "mac": "…", "n": 4, "text": "…" }`

**`mac`**: `{ "v": 1, "what": "mac", "mac": "…", "called": "Clara’s MacBook", "wrote": 1766500000, "texts": 212, "drive": "iCloud Drive" }`. `drive` says that this folder travels by itself and takes nothing in from relays.

**`side`** holds what stands beside a text: `aside` (passages set aside: `id`, `text`, `when`, `how`, `after`), `asideGone` (ids that were used or thrown away, with their time), `meant`, `sources`, `next`, `caret`, `article`, `published`. A field that a reader doesn't know can be left alone.

A `v` above 1 was written by a newer app.

## Several Macs

Each Mac writes only its own events, so none can erase another's. `clock` says how much of each Mac's writing a version has taken in. A version whose clock is at least as high everywhere is the newer one. If neither is, both are true, and the two are joined:

1. The ancestor is the newest earlier version that both clocks include. There may be none.
2. The unit is the sentence, with its space or line break. A sentence is left out only where one side removed it and the other left it as it was in the ancestor.
3. Where both sides changed the same sentence, both stand there, one after the other, and `places` names them until the author chooses.
4. The clock of the result is the highest of both. A joined version takes no number of its own.
5. The Trash loses against writing.

The rules are in `Packages/WriterFoundation/Sources/WriterFoundation/TextMerge.swift` and `Packages/WriterNostr/Sources/WriterNostr/Sync/SyncedText.swift`, and `SyncHistoriesTests` tries them.

A reader that only wants the texts back takes the newest version of each, and joins without an ancestor where there are several.
