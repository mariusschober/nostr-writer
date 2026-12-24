import Foundation
import Testing
@testable import WriterFoundation

/// "|" is the caret, "[…]" with ⟦ ⟧ a selection.
private func read(_ marked: String) -> TextMoves {
    var letters: [UInt16] = [], from: Int?, to: Int?
    for one in marked.utf16 {
        switch one {
        case 0x7C: from = letters.count; to = from
        case 0x27E6: from = letters.count
        case 0x27E7: to = letters.count
        default: letters.append(one)
        }
    }
    return TextMoves(letters, selection: from!..<to!)
}

private func apply(_ move: TextMove, to letters: [UInt16]) -> [UInt16] {
    Array(letters[..<move.range.lowerBound]) + Array(move.replacement.utf16) + Array(letters[move.range.upperBound...])
}

private func shown(_ letters: [UInt16], _ selection: Range<Int>) -> String {
    let part = { (range: Range<Int>) in String(decoding: letters[range], as: UTF16.self) }
    let before = part(0..<selection.lowerBound), after = part(selection.upperBound..<letters.count)
    return selection.isEmpty ? before + "|" + after : before + "⟦" + part(selection) + "⟧" + after
}

private typealias Command = (TextMoves) -> TextMove?

/// Each case is also undone, and the text must be what it was, to the byte.
private func check(_ cases: [(String, String?)], _ name: String = "", source: SourceLocation = #_sourceLocation, _ command: Command) {
    for (old, new) in cases {
        let moves = read(old), move = command(moves)
        guard let move else { #expect(new == nil, "\(name): nothing happened to \(old)", sourceLocation: source); continue }
        let after = apply(move, to: moves.text)
        #expect(shown(after, move.selection) == new, "\(name): \(old)", sourceLocation: source)
        let words = Array(moves.text[move.range]), end = move.range.lowerBound + move.replacement.utf16.count
        #expect(Array(after[..<move.range.lowerBound]) + words + Array(after[end...]) == moves.text, sourceLocation: source)
    }
}

private let english = QuoteMarks(language: "en"), german = QuoteMarks(language: "de"), french = QuoteMarks(language: "fr")

@Suite struct TextMovesTests {
    @Test func returnMakesWhatOneExpects() {
        check([
            ("One.|", "One.\n\n|"),
            ("One. |Two.", "One.\n\n|Two."),
            ("One.| Two.", "One.\n\n|Two."),
            ("One |  two.", "One\n\n|two."),
            ("|One.", "\n\n|One."),
            ("|", nil),
            ("|\nOne.", nil),
            ("One.\n\n|", nil),
            ("One.\n|", "One.\n\n|"),
            ("One.\n\n|\n\nTwo.", nil),
            ("One.|\n\nTwo.", "One.\n\n|\n\nTwo."),
            ("One.\n|\nTwo.", "One.\n\n|\n\nTwo."),
            ("One.\n\n\n|Two.", nil),
            ("# Title|", "# Title\n\n|"),
            ("# Title|\nWords", "# Title\n\n|\n\nWords"),
            ("# Ti|tle", "# Ti\n\n|tle"),
            ("One ⟦gone⟧ two", "One\n\n|two"),
            ("One\r\n\r\nTwo|", "One\r\n\r\nTwo\r\n\r\n|"),
            // Lists
            ("- one|", "- one\n- |"),
            ("- one |two", "- one\n- |two"),
            ("* one|", "* one\n* |"),
            ("- one\n- |", "- one\n\n|"),
            ("- one\n- |\nWords", "- one\n\n|\n\nWords"),
            ("- |", "|"),
            ("- one\n  - two\n  - |", "- one\n  - two\n- |"),
            ("1. one\n   - two\n   - |\n2. three", "1. one\n   - two\n2. |\n3. three"),
            ("1. one|", "1. one\n2. |"),
            ("1. one|\n2. two\n3. three", "1. one\n2. |\n3. two\n4. three"),
            ("4) one|\n5) two", "4) one\n5) |\n6) two"),
            ("9. one|\n10. two", "9. one\n10. |\n11. two"),
            ("- [x] done|", "- [x] done\n- [ ] |"),
            ("- [ ] open|", "- [ ] open\n- [ ] |"),
            ("1. one|\n\nWords\n\n7. seven", "1. one\n2. |\n\nWords\n\n7. seven"),
            // Quotations
            ("> said|", "> said\n> |"),
            ("> said |more", "> said\n> |more"),
            ("> said\n> |", "> said\n\n|"),
            (">said|", ">said\n> |"),
            // Lines broken by hand
            ("Roses\nViolets|", "Roses\nViolets\n|"),
            ("Roses  \nViolets|", "Roses  \nViolets  \n|"),
            ("Roses\\\nViolets|", "Roses\\\nViolets\\\n|"),
            // Code
            ("```\n  let a|\n```", "```\n  let a\n  |\n```"),
            ("```\na|", "```\na\n|"),
            ("---\ntitle: a|\n---\nb", "---\ntitle: a\n|\n---\nb"),
        ], "Return") { $0.newParagraph() }
    }

    @Test func aLineBreaksWithinItsParagraph() {
        check([
            ("Roses|", "Roses  \n|"),
            ("Roses |are", "Roses  \n|are"),
            ("- item|", "- item  \n  |"),
            ("> said|", "> said  \n> |"),
            ("```\n a|\n```", "```\n a\n |\n```"),
            ("|", nil),
        ], "⇧Return") { $0.newLine() }
    }

    @Test func backTakesBackWhatReturnMade() {
        check([
            ("One.\n\n|", "One.|"),
            ("One.\n\n|Two.", "One. |Two."),
            ("One.  \n\n|Two.", "One. |Two."),
            ("One.\n|Two.", nil),
            ("One|", nil),
            ("|One", nil),
            ("- |one", "|one"),
            ("- one\n- |", "- one\n|"),
            ("  - |one", "|one"),
            ("1. one\n2. |two\n3. three", "1. one\n|two\n2. three"),
            ("# |Title", "|Title"),
            ("> |said", "|said"),
            ("> > |said", "> |said"),
            ("- o|ne", nil),
            ("```\n\n|a\n```", nil),
        ], "⌫") { $0.back() }
    }

    @Test func returnAndBackLeaveNothingBehind() {
        for text in ["One. |Two.", "One.|", "- one|", "1. one|\n2. two", "> said|"] {
            let moves = read(text), made = moves.newParagraph()!
            let after = TextMoves(apply(made, to: moves.text), selection: made.selection)
            let back = after.back()
            #expect(back != nil, "\(text)")
        }
    }

    @Test func tabMovesAnItem() {
        check([
            ("- one\n- two|", "- one\n  - two|"),
            ("- one|", nil),
            ("- one\n- two|\n  - three", "- one\n  - two|\n    - three"),
            ("1. one\n2. two|\n3. three", "1. one\n   1. two|\n2. three"),
            ("- a\n  - b\n- c|", "- a\n  - b\n  - c|"),
            ("Words|", nil),
            ("# Title|", nil),
            ("```\na|\n```", "```\na  |\n```"),
            ("- a\n⟦- b\n- c⟧", "- a\n  ⟦- b\n  - c⟧"),
        ], "⇥") { $0.tab(isOut: false) }
        check([
            ("- one\n  - two|", "- one\n- two|"),
            ("- one\n- two|", nil),
            ("1. one\n   1. two|\n2. three", "1. one\n2. two|\n3. three"),
            ("- a\n  - b|\n    - c", "- a\n- b|\n  - c"),
            ("```\n    a|\n```", "```\n  a|\n```"),
        ], "⇧⇥") { $0.tab(isOut: true) }
    }

    @Test func aMarkGoesAroundTheWords() {
        check([
            ("a ⟦kitchen knife⟧", "a “⟦kitchen knife⟧”"),
            ("a ⟦kitchen knife ⟧b", "a “⟦kitchen knife⟧” b"),
            ("⟦- a⟧", "- “⟦a⟧”"),
            ("a |b", nil),
            ("```\n⟦a⟧\n```", nil),
        ], "\"") { $0.surround(with: "\"", english) }
        check([("a ⟦b⟧", "a „⟦b⟧“")]) { $0.surround(with: "\"", german) }
        check([("a ⟦b⟧", "a «\u{A0}⟦b⟧\u{A0}»")]) { $0.surround(with: "\"", french) }
        check([("a ⟦b⟧", "a ‘⟦b⟧’")]) { $0.surround(with: "'", english) }
        check([("a ⟦b⟧", "a (⟦b⟧)")]) { $0.surround(with: "(", english) }
        check([("a ⟦b⟧", "a [⟦b⟧]")]) { $0.surround(with: "[", english) }
        check([("a ⟦b⟧", "a *⟦b⟧*"), ("a *⟦b⟧*", "a **⟦b⟧**"), ("⟦a\n\nb⟧", "*⟦a*\n\n*b⟧*")]) { $0.surround(with: "*", english) }
        check([("a ⟦b⟧", "a `⟦b⟧`")]) { $0.surround(with: "`", english) }
        check([("a ⟦b⟧", "a ~⟦b⟧~")]) { $0.surround(with: "~", english) }
        check([("a ⟦b⟧", nil)]) { $0.surround(with: "x", english) }
    }

    @Test func boldIsASwitch() {
        check([
            ("a kni|fe b", "a **kni|fe** b"),
            ("a **kni|fe** b", "a kni|fe b"),
            ("a __kni|fe__ b", "a kni|fe b"),
            ("a ⟦kitchen knife⟧", "a **⟦kitchen knife⟧**"),
            ("a **⟦kitchen knife⟧**", "a ⟦kitchen knife⟧"),
            ("a ⟦**kitchen knife**⟧", "a ⟦kitchen knife⟧"),
            ("a ⟦kitchen knife ⟧b", "a **⟦kitchen knife⟧** b"),
            ("a *⟦knife⟧*", "a ***⟦knife⟧***"),
            ("a ***⟦knife⟧***", "a *⟦knife⟧*"),
            ("⟦a **b** c⟧", "**⟦a b c⟧**"),
            ("**some ⟦words⟧ here**", "**some** ⟦words⟧ **here**"),
            ("**⟦some⟧ words**", "⟦some⟧ **words**"),
            ("⟦One.\n\nTwo.⟧", "**⟦One.**\n\n**Two.⟧**"),
            ("**⟦One.**\n\n**Two.⟧**", "⟦One.\n\nTwo.⟧"),
            ("⟦- one\n- two⟧", "- **⟦one**\n- **two⟧**"),
            ("a |", "a **|**"),
            ("a **|**", "a |"),
            ("```\n⟦a⟧\n```", nil),
        ], "⌘B") { $0.emphasise(isBold: true) }
        check([
            ("a kni|fe", "a *kni|fe*"),
            ("a _kni|fe_", "a kni|fe"),
            ("a **⟦knife⟧**", "a ***⟦knife⟧***"),
            ("a ***⟦knife⟧***", "a **⟦knife⟧**"),
            ("snake_ca|se_name", "*snake_ca|se_name*"),
            ("a |", "a *|*"),
            ("a *|*", "a |"),
        ], "⌘I") { $0.emphasise(isBold: false) }
    }

    @Test func wordsBecomeALink() {
        check([
            ("a ⟦knife⟧ b", "a [knife](|) b"),
            ("a kni|fe b", "a [knife](|) b"),
            ("a |", "a [|]()"),
            ("a [kni|fe](https://a.b/c) b", "a [knife](⟦https://a.b/c⟧) b"),
            ("⟦a\n\nb⟧", nil),
        ], "⌘K") { $0.link() }
        check([
            ("a ⟦knife⟧ b", "a [knife](https://a.b/c_%28d%29)| b"),
            ("a |b", nil),
            ("⟦https://x.y⟧", nil),
        ], "⌘V") { $0.link(to: " https://a.b/c_(d)\n") }
        check([("a ⟦knife⟧ b", nil)]) { $0.link(to: "two words") }
        check([("a ⟦knife⟧ b", nil)]) { $0.link(to: "javascript:alert(1)") }
    }

    @Test func headingsQuotationsAndLists() {
        check([("Ti|tle", "## Ti|tle"), ("## Ti|tle", "Ti|tle"), ("# Ti|tle", "## Ti|tle"), ("- Ti|tle", "## Ti|tle"), ("|", "## |"), ("```\na|\n```", nil)], "Heading") { $0.heading(2) }
        check([("### Ti|tle", "Ti|tle"), ("Ti|tle", nil), ("- Ti|tle", nil)], "No heading") { $0.heading(0) }
        check([("sa|id", "> sa|id"), ("> sa|id", "sa|id"), ("⟦a\n\nb⟧", "> ⟦a\n>\n> b⟧"), ("⟦> a\n>\n> b⟧", "⟦a\n\nb⟧")], "⌥⌘B") { $0.quotation() }
        check([("a|", "- a|"), ("- a|", "a|"), ("1. a|", "- a|"), ("⟦a\nb⟧", "- ⟦a\n- b⟧")], "Bullets") { $0.list(.bullets) }
        check([("⟦a\nb⟧", "1. ⟦a\n2. b⟧"), ("- a|", "1. a|")], "Numbers") { $0.list(.numbers) }
        check([("a|", "- [ ] a|"), ("- [x] a|", "a|")], "Tasks") { $0.list(.tasks) }
        check([("a kni|fe", "a `kni|fe`"), ("a `kni|fe`", "a kni|fe"), ("⟦a\nb⟧", "```\n⟦a\nb⟧\n```"), ("```\n⟦a\nb⟧\n```", "⟦a\nb⟧"), ("|", "```\n|\n```")], "Code") { $0.code() }
    }

    @Test func wordsHideFromReaders() {
        check([
            ("a ⟦secret⟧ b", "a <!-- ⟦secret⟧ --> b"),
            ("a <!-- sec|ret --> b", "a sec|ret b"),
            ("One| two.", "<!-- One| two. -->"),
            ("- it|em", "<!-- - it|em -->"),
            ("<!-- - it|em -->", "- it|em"),
            ("⟦One.\n\nTwo.⟧", "<!-- ⟦One. -->\n\n<!-- Two.⟧ -->"),
            ("a--|b", nil),
            ("|", nil),
        ], "⌘/") { $0.hide() }
    }

    @Test func quotesAreSetInTheLanguage() {
        func type(_ words: String, _ marks: QuoteMarks, _ text: String = "") -> String {
            var letters = Array(text.utf16)
            for one in words.utf16 {
                letters.append(one)
                if let move = TextMoves(letters, selection: letters.count..<letters.count).setSign(marks) { letters = apply(move, to: letters) }
            }
            return String(decoding: letters, as: UTF16.self)
        }
        #expect(type("\"ready\" -- and...", english) == "“ready” – and…")
        #expect(type("\"bereit\" -- und...", german) == "„bereit“ – und…")
        #expect(type("\"prête\" -- et...", french) == "«\u{A0}prête\u{A0}» – et…")
        #expect(type("She said 'no' and didn't.", english) == "She said ‘no’ and didn’t.")
        #expect(type("\"'No,' she said.\"", english) == "“‘No,’ she said.”")
        #expect(type("the '90s", english) == "the ’90s")
        #expect(type("a --- b", english) == "a — b")
        #expect(type("(\"a\") *\"b\"*", english) == "(“a”) *“b”*")
        #expect(type("---", english) == "---")
        #expect(type("- --", english) == "- --")
        #expect(type("`\"a\" -- '`", english) == "`\"a\" -- '`")
        #expect(type("[a](https://x.y/a--b", english) == "[a](https://x.y/a--b")
        #expect(type("<!-- a -->", english) == "<!-- a -->")
        #expect(type("| a | -- |", english) == "| a | -- |")
        #expect(type("\"a\" -- b", english, "```\n") == "```\n\"a\" -- b")
        #expect(type("....", english) == "….")
        #expect(type("- \"a\"", english) == "- “a”")
        #expect(type("Geht's?", german) == "Geht’s?")
        #expect(type("\"a\" it's", .plain) == "\"a\" it's")
        // A quote or a dash that was undone stays plain.
        #expect(type("-", english, "a --") == "a ---")
    }

    @Test func clicksTakeAWordASentenceAParagraph() {
        let text = Array("- One two. Three four!  \n\nFive.".utf16), moves = TextMoves(text, selection: 0..<0)
        func part(_ range: Range<Int>) -> String { String(decoding: text[range], as: UTF16.self) }
        #expect(part(moves.unit(.word, at: 7)) == "two")
        #expect(part(moves.unit(.sentence, at: 7)) == "One two.")
        #expect(part(moves.unit(.sentence, at: 10)) == "One two.")
        #expect(part(moves.unit(.sentence, at: 14)) == "Three four!")
        #expect(part(moves.unit(.paragraph, at: 7)) == "- One two. Three four!  ")
        let start = moves.unit(.sentence, at: 14)
        #expect(part(moves.dragged(.sentence, from: start, to: 28)) == "Three four!  \n\nFive.")
        #expect(part(moves.dragged(.sentence, from: start, to: 4)) == "One two. Three four!")
        var chosen = 14..<14, seen: [String] = []
        for _ in 0..<4 { chosen = TextMoves(text, selection: chosen).more; seen.append(part(chosen)) }
        #expect(seen == ["Three four!", "- One two. Three four!  ", part(0..<text.count), part(0..<text.count)])
    }

    @Test func aSentenceMoves() {
        check([
            ("One|. Two. Three.", "Two. ⟦One.⟧ Three."),
            ("Two. ⟦One.⟧ Three.", "Two. Three. ⟦One.⟧"),
            ("One.  T|wo.", nil),
            ("One.\n\nT|wo. Three.", "One.\n\nThree. ⟦Two.⟧"),
            ("One. T|wo.\n\nThree.", "One.\n\n⟦Two.⟧ Three."),
            ("O|ne.\n\nTwo.", "⟦One.⟧ Two."),
            ("O|ne.\n\n# Head\n\n- item\n\nTwo.", "# Head\n\n- item\n\n⟦One.⟧ Two."),
            ("- O|ne. Two.", "- Two. ⟦One.⟧"),
            ("- One. T|wo.\n\nThree.", nil),
            ("⟦One. Two.⟧ Three.", "Three. ⟦One. Two.⟧"),
            ("你|好。再见。", "再见。⟦你好。⟧"),
            ("```\nOne|. Two.\n```", nil),
        ], "⌃⌘→") { $0.moveSentence(1) }
        check([
            ("One. T|wo.", "⟦Two.⟧ One."),
            ("One.\n\n⟦Two.⟧ Three.", "One. ⟦Two.⟧\n\nThree."),
            ("One.\n\nT|wo.", "One. ⟦Two.⟧"),
            ("One.\n\nT|wo.\n\nThree.", "One. ⟦Two.⟧\n\nThree."),
            ("O|ne. Two.", nil),
        ], "⌃⌘←") { $0.moveSentence(-1) }
    }

    @Test func aParagraphMoves() {
        check([
            ("O|ne.\n\nTwo.", "Two.\n\nO|ne."),
            ("O|ne.\n\nTwo.\n", "Two.\n\nO|ne.\n"),
            ("One.\n\nT|wo.", nil),
            ("Ro|ses\nViolets\n\nTwo.", "Two.\n\nRo|ses\nViolets"),
            ("O|ne.\n\n- a\n- b", "- a\n- b\n\nO|ne."),
            ("O|ne.\n\n```\na\n\nb\n```", "```\na\n\nb\n```\n\nO|ne."),
            ("- a|\n- b", "- b\n- a|"),
            ("- a|\n  - c\n- b", "- b\n- a|\n  - c"),
            ("1. a|\n2. b\n3. c", "1. b\n2. a|\n3. c"),
            ("- b|", nil),
            ("- a\n  - c|\n- b", nil),
            ("# A|\n\none\n\n## B\n\n# C\n\ntwo", "# C\n\ntwo\n\n# A|\n\none\n\n## B"),
            ("# A\n\n## B|\n\nb\n\n# C\n\nc", "# A\n\n# C\n\nc\n\n## B|\n\nb"),
            ("O|ne.\n# H\nTwo.", "# H\nO|ne.\n\nTwo."),
        ], "⌃⌘↓") { $0.moveParagraph(1) }
        check([
            ("Two.\n\nO|ne.", "O|ne.\n\nTwo."),
            ("# A\n\n# C\n\nc\n\n## B|\n\nb", "# A\n\n## B|\n\nb\n\n# C\n\nc"),
            ("1. a\n2. b|", "1. b|\n2. a"),
            ("---\ntitle: a\n---\n\nO|ne.", nil),
            ("words\n\n# A|", nil),
        ], "⌃⌘↑") { $0.moveParagraph(-1) }
    }

    @Test func cuttingLeavesNoHole() {
        func cut(_ marked: String) -> String {
            let moves = read(marked), range = moves.hole(moves.selection)
            return String(decoding: moves.text[..<range.lowerBound] + moves.text[range.upperBound...], as: UTF16.self)
        }
        for (old, new) in [("One ⟦two⟧ three.", "One three."), ("One ⟦two⟧.", "One."), ("⟦One.⟧ Two.", "Two."), ("One. ⟦Two.⟧", "One."), ("- ⟦One.⟧ Two.", "- Two."),
                           ("One ⟦two ⟧three.", "One three."), ("un⟦do⟧ it", "un it"), ("a ⟦b⟧, c", "a, c"), ("(a ⟦b⟧)", "(a)"), ("One. ⟦Two.⟧ Three.", "One. Three."), ("a⟦ ⟧b", "ab")] {
            #expect(cut(old) == new, "\(old)")
        }
    }

    @Test func twentyThousandMovesLoseNothing() {
        var chance = SystemRandomNumberGenerator()
        func book(_ gap: String) -> String {
            var number = 0
            return (0..<Int.random(in: 1...7, using: &chance)).map { _ -> String in
                let mark = ["", "", "", "- ", "# ", "## ", "> "].randomElement(using: &chance)!
                return mark + (0..<Int.random(in: 1...4, using: &chance)).map { _ in number += 1; return "Sentence \(number) is here\([".", "!", "?", "…"].randomElement(using: &chance)!)" }.joined(separator: gap)
            }.joined(separator: "\n\n")
        }
        func sentences(_ text: [UInt16]) -> [String] { TextMoves(text, selection: 0..<0).lines.flatMap { line in TextMoves(text, selection: 0..<0).pieces(line).map { String(decoding: text[$0], as: UTF16.self) } }.sorted() }
        var moved = 0, returned = 0
        for round in 0..<2_000 {
            // Between two paragraphs there is one space, whatever it was before.
            let gap = round.isMultiple(of: 4) ? "  " : " "
            var text = Array(book(gap).utf16), caret = Int.random(in: 0...text.count, using: &chance), selection = caret..<caret
            let all = sentences(text)
            for _ in 0..<10 {
                let step = Bool.random(using: &chance) ? 1 : -1, isSentence = Bool.random(using: &chance)
                let moves = TextMoves(text, selection: selection)
                guard let move = isSentence ? moves.moveSentence(step) : moves.moveParagraph(step) else { caret = Int.random(in: 0...text.count, using: &chance); selection = caret..<caret; continue }
                let after = apply(move, to: text)
                #expect(sentences(after) == all); #expect(move.cause == .moving)
                // A paragraph that lost its only sentence is gone and can't come back,
                // and two lists that nothing separates any more are one.
                let hasLists = moves.lines.filter(\.isList).count > 1
                if gap == " ", isSentence || !hasLists, moves.lines.count == TextMoves(after, selection: 0..<0).lines.count {
                    let then = TextMoves(after, selection: move.selection), back = isSentence ? then.moveSentence(-step) : then.moveParagraph(-step)
                    let isSame = back.map { apply($0, to: after) } == text
                    #expect(isSame, "\(String(decoding: text, as: UTF16.self)) \(selection) \(step) \(isSentence)")
                    returned += 1
                }
                text = after; selection = move.selection; moved += 1
            }
        }
        #expect(moved > 5_000 && returned > 3_000)
    }
}
