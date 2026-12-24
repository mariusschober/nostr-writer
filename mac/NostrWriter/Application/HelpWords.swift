import Foundation

/// One page of Help. It says what the app does and why, in a minute.
struct HelpPage: Identifiable, Hashable {
    let title: String
    let paragraphs: [String]
    var id: String { title }

    func matches(_ asked: String) -> Bool {
        let words = asked.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in ([title] + paragraphs).contains { $0.localizedStandardContains(word) } }
    }

    /// Where a page and the app differ, the page is changed.
    static let all: [HelpPage] = words.components(separatedBy: "\n## ").map { page in
        var parts = page.components(separatedBy: "\n\n")
        let title = parts.removeFirst().replacingOccurrences(of: "## ", with: "")
        return HelpPage(title: title, paragraphs: parts.map { $0.replacingOccurrences(of: "\n", with: " ") })
    }

    private static let words = #"""
## Writing

Open the app and type. There is nothing to set up: no account, no name for the text, no question.

The sentence you are writing is fresh. When it is finished, it dries. **⌘D** lets the light fall on the sentence you are in, then on the paragraph, then on everything. **⌥⌘T** keeps the line you write on at one height.

Your text is plain Markdown. `#` begins a heading, two stars around a word make it bold, and `-` begins a list that Return goes on with. Any other app can read it, today and in thirty years.

Nostr Writer never writes for you. It completes nothing, corrects nothing and gives no marks.

## Your texts

Every text is an ordinary file in a folder of yours. It is called after its first line until you give it a name. It is saved while you write, and you are never asked.

**⌃⌘S** shows your texts in the margin. **⌘O** finds every one of them by a word in its title or in one of its sentences. Commands are there as well: try `write 25` or `night`.

The folder can lie in iCloud Drive, in another cloud or on a disk. If another app changes a file while you write, its words come in and are marked. Yours stay.

## Earlier versions

The app keeps how a text was, encrypted, on this Mac: everything from the last week, one an hour from the last month, one a day from before that.

**⌥⌘↑** shows what the sentence you are in used to say. *Changes*, in Revise, shows the whole text as it was then, and puts back one sentence or all of them.

You can switch this off, or empty it, under **⌘,** in *Folder, versions, keys and relays*.

## Revising

**⌘2** looks at your text in four ways. *Rhythm* shows how long your sentences are. *Words* shows what a sentence could do without. *Changes* shows what you did since. *Sources* shows what you didn’t type. **↓** goes to the next mark, **Return** does what it says, **Esc** leaves it be.

**⌥⌘L** reads aloud. Press Return when a sentence limps, and the caret stands before it.

**⌥⌘X** sets a sentence aside. What you cut lies there too, for thirty days.

The app points, you decide. It doesn’t know what good writing is, and it doesn’t pretend to.

## On all your Macs

You can keep a second copy of your texts on relays. Relays are independent servers, and anybody can run one. Press **⌘O** and type `copies`.

Every text is encrypted on this Mac before it leaves. A relay sees that something was stored, when, roughly how much, and the internet address it came from. It sees no word and no title.

*Kept* means that the app fetched the text back and compared it, not only that it was sent.

Two Macs can write in the same text, also without a network. When you rest, each takes in what the other wrote. If you changed the same sentence on both, both stay until you choose.

## One sheet of paper

The key to your copies was made on your Mac, and nobody else has it. Print the recovery sheet and put it where your passport is. With the sheet and one relay, a new Mac has everything again.

Whoever finds the sheet can read your texts. If it is lost, make a new key in *Copies*. The old sheet then opens nothing new, but what somebody already copied, they can still read.

Nobody can send you a new sheet. There is nobody who could.

## Publishing

**⌘3** shows your article as readers will get it. **Publish** signs it with your name and sends it to the relays you chose.

Then the app fetches it back from each of them. It says *published* only after that. If a relay doesn’t answer, the app keeps trying, and you can go on writing.

You can revise an article at any time. Its address stays the same, so every link to it keeps working. Copies that others have made stay as they are, and nothing takes a text back for certain.

What stands between `<!--` and `-->` never reaches readers. **⌘/** hides a passage that way.

**⇧⌘N** says one sentence. It goes out after four seconds, and until then you can take it back.

## Your name on Nostr

On Nostr you are a pair of keys. The public one, the *npub*, is your name. The private one, the *nsec*, signs what you publish. Nobody can reset it.

It lies in this Mac’s Keychain and is never sent anywhere. Keep a copy, for example in a password manager: **⌘,**, then *Folder, versions, keys and relays*, then *Your name on Nostr*. Whoever has it can publish as you.

It is not the key to your texts. If you lose one of the two, you still have the other.

## Sessions

**⇧⌘F** begins a session: some minutes, or some words, with this text and nothing else. *Gently* clears everything away, and you can leave whenever you like. *Locked* holds this Mac on the page until you are done.

**Esc** ends a locked session early. It takes ten seconds, never longer. Force Quit, logging out and switching off always work, and after them nothing is locked.

The line at the top burns while you are at your text, also while you think. Only words you type count, not words you paste. Nobody keeps score, and neither does the app.

## Where words come from

*Sources*, in Revise, shows what you typed here and what was pasted, dictated or brought in. It is for your eyes.

If you want to show others how a text came about, switch on the writing record. It keeps every change, encrypted, on this Mac, and you can export a page from it that says how much was typed, pasted and revised, and when.

It does not prove that a human wrote the text. Someone can type out what a machine wrote, and no app can see that.

## Paper and other formats

**File › Export** makes a PDF or a Word document, and **⌘P** prints. *Editorial* is for reading, *Manuscript* for editors and submissions.

A *document archive* is a ZIP with the text and its pictures. It holds no history and no keys.

An export is a copy of this moment. The file stays the original.

## If something goes wrong

What you need to know stands at the lower edge of the page, first where your text is, then what happened, then what you can do.

After a crash or a power cut you are where you were. At most your last ten seconds are missing.

If a key is missing, your texts open as always. Only earlier versions and second copies need it, and the recovery sheet brings it back.

## Moving and removing

To move to another Mac, use the recovery sheet there, or copy the folder with your texts. Your Nostr name moves with your nsec.

**Erase Private Data…**, under **⌘,** in *Folder, versions, keys and relays*, deletes what the app keeps for itself, and your keys if you say so. Do it before you remove the app. It touches neither your texts nor what you published.

**Help › Check for Updates…** opens the page with all versions in your browser. The app never downloads or installs anything by itself.

If its makers disappeared tomorrow, writing, exporting, publishing and your copies would go on working.
"""#
}
