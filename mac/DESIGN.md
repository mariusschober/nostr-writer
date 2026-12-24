# The design of Nostr Writer

This page says what the app now is. Where it differs from the frozen contracts in [`product/mac`](../product/mac/README.md), this page wins.

1. **The sentence is the unit.** You do not write a page, you write one sentence, and then the next. Ink, light, rhythm, moving, versions, merging and listening all work on sentences.
2. **Nothing moves but your words.** No window, bar, colour or line moves by itself while someone writes. What must move takes the time given below and stops at the next key.
3. **Safe before secret.** First a text is never lost, then it is private, then it is in step on every Mac. Nothing that protects a text may wait for a key, a network, a relay, an entitlement or a choice.

The app never writes for anybody. It does not write, complete, predict, correct or score, and it never claims to prove that a human wrote a text. While someone writes there are no red lines, no numbers and no advice.

## What replaces the older rules

| Older rule | Now |
|---|---|
| Nothing is saved without ⌘S; recovery is an encrypted copy (DATA, M08) | The file itself is written while one writes. Versions are kept beside it, encrypted. |
| The first launch asks about recording (UX, M03) | The first launch asks nothing. The writing record is offered where it is used. |
| Recovery and history need the protected Keychain (SECURITY) | Nothing needs it. Keys lie where the build may put them, and a recovery sheet opens everything. |
| Both versions of an outside change stay whole, and nothing is merged (M11) | Both stay whole as versions, and the page holds them joined by sentence, with the places marked. |
| Private drafts are kind 31234 under the author's key (NOSTR, M42, M43) | Texts are kept under a library key. A draft under the author's own key is a choice, for other Nostr apps. |
| The release needs an application identifier and Keychain groups (M04, M57) | The release needs neither. |

The rows describe the goal of the current work; the [evidence](../product/mac/evidence/INDEX.md) says what is built and tested.

## Three papers

sRGB. *As the Mac* chooses day or night.

| Colour | Use | Day | Lamp | Night |
|---|---|---|---|---|
| paper | the page | `#FAF9FB` | `#F7F0E4` | `#15121C` |
| ink | the words | `#1E1A29` | `#2B211B` | `#EAE7F0` |
| fresh | the sentence being written | `#403585` | `#6B3A1E` | `#D0C6F7` |
| quiet | signs of Markdown, captions, footers | `#6B6576` | `#74695B` | `#9C96AB` |
| rest | text outside the light; deliberately faint, raised to a contrast of 4.5 when the system asks for more contrast | `#A29DAD` | `#B0A595` | `#5E586D` |
| line | hairlines, traffic lights while writing | `#E5E2EA` | `#E6DCCB` | `#2B2638` |
| raise | surfaces above the page | `#FFFFFF` | `#FDF8EE` | `#1F1B29` |
| ember | small text that needs attention | `#C9431C` | `#B93E17` | `#FF935C` |
| caret | the caret, the underline of a chosen word | `#E4572E` | `#DD5128` | `#FF8A4F` |
| violet | links | `#5A3DB3` | `#6A3F9E` | `#B8A5FE` |
| second | text from elsewhere, insertions | `#1F6F7A` | `#2B6A5E` | `#7CC7CF` |
| mark | tint behind a sentence that is meant | `#ECE7F8` | `#EFE3CF` | `#2A2342` |
| select | selection | `#DCD4F4` | `#E9D8BC` | `#3A3160` |

With *Increase contrast*, `rest` rises to at least 4.5 : 1 and hairlines to 3 : 1.

## Type

Sizes are points in a window of 1240 × 800.

| Use | Face | Size and line |
|---|---|---|
| Writing | Recursive, a little casual (`MONO` 0, `CASL` .35), weight 390, at Night 370; bold 680 | 20 on 34, 68 characters, so 680 wide |
| First heading | Recursive, 640 | 27 on 38 |
| Second heading | Recursive, 680 | 20 on 34 |
| Further headings | Recursive, 560 | 20 on 34 |
| Code | Recursive, `MONO` 1 | 20 on 34 |
| Typewriter | Courier Prime | 23 where Recursive is 20 |
| Book | Literata | 21.5 where Recursive is 20 |
| System Mono | the system's | 19 where Recursive is 20 |
| Reading view | Newsreader | title 56 on 60, body 21 on 33, headings 27 on 36 |
| The app itself | the system's | 13 on 19, footer 12.5 |

Size 14 to 32, measure 50 to 90 characters. All weights of Recursive are equally wide, so nothing shifts when a word becomes bold.

## Motion

One ease-out for all. The next key ends any movement. With *Reduce Motion* every time is zero.

| What | Milliseconds |
|---|---|
| A letter appears | 0 |
| The caret after a jump | 90 |
| The bar comes back | 120 |
| The writing line moves up | 160 |
| The light goes to another sentence | 180 |
| The drawer | 200 |
| From one place to another | 220 |
| The bar leaves | 400 |
| The keyhole opens | 700 |
| Ink dries | 900 |

The caret is 2.5 wide and breathes in 3.4 seconds, six times, then it stands still.

## Keys

| Anywhere | |
|---|---|
| ⌘1 ⌘2 ⌘3 | Write, Revise, Publish |
| ⌘O | Open anything, do anything |
| ⌘N | New text |
| ⌃⌘S | Your texts, in the margin |
| ⌘, | How the page looks |
| ⌘F ⌘G ⌥⌘F | Find, next, replace |
| ⌃⌘F | Full screen |
| ⇧⌘F | Begin or end a session |
| ⇧⌘N | Say one sentence |

| With the sentence | |
|---|---|
| ⌃⌘→ ⌃⌘← | Move it on or back |
| ⌃⌘↓ ⌃⌘↑ | Move the paragraph |
| ⇧⌘↩ | Select it, then more |
| ⌥⌘↑ ⌥⌘↓ | Its earlier versions |
| ⌥⌘X | Set it aside |
| ⌥⌘L | Listen from here |
| ⌘D | Light on the sentence |
| ⌥⌘T | Writing line stays in place |

| With the words | |
|---|---|
| ⌘B ⌘I | Bold, italic, and off again |
| ⌘K | Link |
| ⌃⌘1 ⌃⌘2 ⌃⌘3 | Heading, ⌃⌘0 for none |
| ⇥ ⇧⇥ | List item in and out |
| ⌥⌘B | Quotation on and off |
| ⌘/ | Hide from readers |
| ⇧⌘V | Paste the bare words |
| ⌥⌘V | Paste as a quotation |
| ⌘+ ⌘− ⌘0 | Larger, smaller, as set |

## The page

- The text storage knows what a piece of the text is (`.writerRole`), never its colour. `PageLook` gives the colour when a paragraph is drawn. So paper, light and ink cost nothing for what is out of sight, and none of them can touch a letter.
- Night uses a slightly lighter weight, so going to Night and back dresses the text again. The lines stay where they are, because every weight of Recursive is equally wide.
- ⌘+ and ⌘− change the size for now, ⌘0 goes back to the size chosen in Settings.
- The files of the typefaces lie flat in `Resources/Fonts`, each family with its licence beside it, because the system looks for typefaces in one folder.
- Esc no longer turns the light off. It is a choice like the paper, and ⌘D changes it.

## The window

- A window shows one text after another. The text that goes is saved first, without a question, and rests: the last six keep caret, place and undo steps. Older ones are saved and closed.
- ⌘N puts the empty page into this window, as "New text" in the drawer does. ⌘Return in ⌘O and a ⌘-click in the drawer open a second window. A page that is empty already is new enough.
- While a session runs, another text opens in a window of its own, because the session belongs to its text.
- A text that goes to the Trash leaves its window to the text written last before it.
- Drawer, settings, notes and ⌘O lie over the margins and never move the column. Below 280 points beside the column they lie on a paper of their own over the page, and the next key takes them away.
- ⌘Z in the drawer takes back what was done there with a file; on the page it takes back words.
- The pages for PDF and print lie over the place where one is (⌥⌘P), with the choice of style and paper size above them. Esc leaves.
- "Save" answers with "Kept at 16:05" and keeps a version, though the text was safe before.

## Reading over a text

- Four lenses lie over the page: Rhythm, Words, Changes, Sources. ⌘2 opens the one this text was last read with, ⌘2 again the next. A mark is chosen or the caret stands in the text, never both; any letter puts the caret back.
- The lenses point. Only Return on a note, or a click on it, changes a word, and that is one undo step.
- "Let be" is remembered in the side file by a short fingerprint of the sentence, so it ends when the sentence changes.
- Words are weighed only around what is in sight. Spelling comes from the system's own dictionary on this Mac.
- Changes shows a page of its own that can't be written on. Putting something back is counted as the author's own earlier words, not as news from another app, and a version of the text is kept first.
- Where words came from is kept as places in the side file and moves along with every edit. The name of the app a passage was copied in is taken only when that app was in front while the clipboard changed; the clipboard itself is not read for it.
- What was marked in earlier versions of the app appears in Sources. New marks also go into the writing record if it is on.
- A passage of more than a sentence that is deleted in one go lies beside the text for 30 days, one set aside on purpose until it is used or thrown away.
- Pause and deletion of the detailed history are in Settings, under the writing record. The inspector is gone.
- A sentence that was moved and changed at once counts as a new one.

## The hands

- What a key or a command does to the text is worked out by `TextMoves`, without a window. `Hands` puts the answer on the page as one undo step with one cause.
- Return, Tab, lists and quotes count as typing, marks as formatting, a moved sentence as a move: the author's words keep where they came from.
- Quotes, dashes and points are typed plain and then set in a second undo step. One ⌘Z brings the plain sign back, and it stays plain.
- Near the caret the rules read about 8,000 letters on both sides. Only moving sentences and paragraphs reads the whole text.
- Pasted pages are read with `XMLDocument`, never with the system's HTML reader, which can load things from the network. A page without any form is pasted as its plain words.
- Pictures lie in `Pictures/` beside the text, under names one can read. Links into the older `….assets/` folders go on working.
- The line for tomorrow is kept in the side file with its place, never in the text.

## Saving

- The text is never locked while its file is written, and nothing is merged into it while a letter is being composed.
- When the file can't be written, the words go into a spare copy in the app's folder, and the page says so. They come back at the next start.
- Only one app at a time works on the texts. A second one hands over to the first and leaves.

### What others can have seen

Another program may write a file it read an hour ago, and a cloud drive takes one of two versions. Such a version has not removed what it
never saw. `FileMemory` (WriterFoundation) knows for each open text at which save a sentence first reached the file, and only a sentence
that the other side can have read may be gone because of it. Versions that iCloud Drive puts aside come in the same way and are only
cleared when the text that holds their words is saved. The part that asks iCloud (`CloudVersions.system`) has not been tried with a real
iCloud Drive.

## Copies on relays

`SYNC-FORMAT.md` describes what lies on a relay.

- Pieces of a text and of what stands beside it share one row of numbers, so a head needs one kind of drawer less.
- What a Mac remembers of each relay lies in a small file of its own instead of a database. It is written after each round and holds no words.
- Each address has its own rising time instead of one for the whole Mac. A long text is not dated minutes ahead that way.
- When a relay is silent, the others are waited for four more seconds. It gets its look when it answers.
- The test relay on the same computer needs Go. `RealRelayTests` runs against it when `RELAY` and `GUEST` are set.
- The key of the library also closes the key to the earlier versions (`Versions/key`), so one sheet of paper opens both. If a key is missing, no other one takes its place without the author's word.
- On the page the code begins with `nwlib1` and goes on in groups of four.
- What comes from another Mac waits until the text rests and is saved. It has a bar beside it until the caret was there, or for ten minutes. The note says when it came in, because the time it was written isn't known.
- A sentence written on both Macs stays twice until the author chooses or writes on in one of the two. Two additions at one place are both kept without a question.
- A name that is taken here gets a number, only here. The other Macs keep theirs.
- Pictures don't travel yet. The text does, and says where its pictures are.
- "Also as a draft in other Nostr apps" is one switch in the menu Publish. Switched off, it asks the relays to delete that draft.

## Sessions

- A session begins with its own app icon: through the keyhole one sees one's page. Asked for in ⌘O (`write 45`) it begins at once, except the very first lock, whose words everybody has read once.
- A gentle session has a goal too. It holds nothing back and ends at once.
- The line at the upper edge is all one sees. Who asks (Esc, ⇧⌘F, the mouse at the upper edge) hears how far it is and how to leave. The menu Session says the same.
- Reading over the text belongs to a session: Write and Revise, earlier wordings, the light and the settings beside the page stay. Publish shows the page and sends nothing. In Revise the lenses and their notes are there, otherwise nothing lies in the margins.
- Every command is either in the list of those that rest or in the list of those that never do; a test walks through the menus. A key whose command rests says why.
- Words are counted three times a second at most, also while the hands never rest, so that the goal comes when it is reached and not at the next pause.
- A paused session holds nothing back, so ending it takes no ten seconds.
- At the goal the Mac is free at once. The window keeps its size until the last sentence is finished and the end is read.
- The end says minutes and words once. Nothing is stored, added up or compared.

## Publishing

- ⌘3 shows the text as readers get it, set from the very words that will be signed. Marks, notes and things set aside are gone there, because they are gone from what is sent.
- That page is drawn with TextKit 1. It is short lived and read only, and needs tables and pictures of any height, which TextKit 2 doesn't lay out reliably yet.
- Nothing leaves before Publish was pressed, and then there are four seconds to take it back.
- An article that is out and unchanged shows where it is and what readers wrote. Topics, picture and relays wait behind one word.
- "Bring it in" compares three texts: what this Mac published last, what the relays have now, and what stands here. Without the first, both stay and the author chooses.
- Pictures lose place, camera and time before they are uploaded. The file on the Mac is untouched.
- Words of readers are data. They are shown as plain text, without links that act and without pictures that load.
- "Say One Sentence" is a card, not a window for a stream: one note, the same four seconds, and a link afterwards.

## With the ears and with the keyboard

- The page is one text called "Text". Marks in the margin, bars, light and the burning line are no elements of their own. VoiceOver's rotors go through headings, sentences and, while revising, marks; a mark is read as its note.
- ⌃⇥ leaves the page and ⇧⌃⇥ comes back the other way, because ⇥ belongs to lists there. The way is: page, notes, lower edge, places.
- What we draw ourselves has a ring 2 wide in the colour of the caret. SwiftUI's own buttons keep the ring of the system.
- With "Differentiate without colour", new words have dots under them.
- Text above 24 points makes everything around it 15 % larger, above 30 points 30 %. The keyhole keeps its size: it is measured for the middle of the smallest window.
- A window in which a private key or the code of a recovery sheet can be read or typed is left out of screen sharing and pictures of the screen.

## On paper

- Editorial: Newsreader 11.5 on 17 in a column 360 wide, about 65 letters in a line. Title 30 on 33, headings 17 on 22 and 13 on 18. Links keep the colour of the text and get a hairline.
- Manuscript: Courier Prime 12 on 24, margins of 72, the first line of a paragraph 36 further in.
- Word files name Georgia and Courier New, because typefaces don't travel with a file.
- A text can nest deeper than any page. Beyond 32 levels of quotations and lists, and 64 of emphasis, the words stand at the last level that has room. None is left out.

## Doors from outside

- Shortcuts, Spotlight and Siri can ask for a new text, add words to a text, and begin a session. The Services menu of other apps has "Quote in Nostr Writer".
- Words only come in, never out. They are marked as words from outside, a quotation as one, with the address of its page if the other app names it.
- Added words stand behind the last paragraph, and the caret stays where it was. A quotation comes behind what is selected and replaces nothing.
- While a session keeps the desk clear, these doors are closed.

## How fast a key is

The aim was 0.2 ms of the main thread for a key. On the owner's MacBook Pro, in a release build at 22c6036, 95 of 100 keys take less than this (median of three runs, our code and the system work it sets off):

| Words | A key | Opening |
| --- | --- | --- |
| 2,000 | 0.42 ms | 0.23 s |
| 20,000 | 1.18 ms | 0.25 s |
| 100,000 | 1.21 ms | 0.44 s |
| 300,000 | 1.33 ms | 0.96 s |

One of the three runs at 300,000 words was far slower, 13 ms; the reason wasn't looked for. The aim isn't met, and the test that asks for it still says so. In the longest text the layout of the paragraph by macOS takes more than a third of the time, by itself more than the aim. A picture on a 120 Hz display lasts 8.3 ms, so a key uses about a sixth of one.
