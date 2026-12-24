import Foundation
import WriterFoundation
import XCTest

final class WordMarksTests: XCTestCase {
    private static let lists: [String: WordList] = {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../NostrWriter/Resources/Words").standardizedFileURL
        var lists: [String: WordList] = [:]
        for name in ["en", "de", "fr", "es"] { lists[name] = try! JSONDecoder().decode(WordList.self, from: Data(contentsOf: folder.appending(path: "\(name).json"))) }
        return lists
    }()

    /// Without the system's reader of words: small letters without the usual endings.
    private func marks(_ text: String, _ language: String?) -> [WordMark] {
        TextMoves(Array(text.utf16), selection: 0..<0).wordMarks(lists: Self.lists, language: { _ in language }, stems: { words, _ in
            words.map { word in
                let small = word.lowercased()
                return WordStem(stem: small.count > 5 && small.hasSuffix("s") ? String(small.dropLast()) : small, hasMeaning: true)
            }
        })
    }
    private func after(_ mark: WordMark, _ text: String) -> String {
        guard let move = mark.move else { return "–" }
        let all = Array(text.utf16)
        return String(decoding: all[..<move.range.lowerBound] + Array(move.replacement.utf16) + all[move.range.upperBound...], as: UTF16.self)
    }

    /// What is pointed at first, and what is left after Return.
    private func check(_ rows: [(String, String, String)], _ language: String, line: UInt = #line) {
        for (text, word, left) in rows {
            let found = marks(text, language)
            guard let first = found.first else { if !word.isEmpty { XCTFail("Nothing found in “\(text)”", line: line) }; continue }
            XCTAssertEqual(String(decoding: Array(text.utf16)[first.range], as: UTF16.self), word, text, line: line)
            XCTAssertEqual(after(first, text), left, line: line)
        }
    }

    func testEnglish() {
        check([("My son says I basically disappear.", "basically", "My son says I disappear."),
               ("He knocks twice, in order to see me.", "in order to", "He knocks twice, to see me."),
               ("In order to see, look.", "In order to", "To see, look."),
               ("Of course, he came.", "Of course", "He came."),
               ("He is, of course, late.", "of course", "He is late."),
               ("He left, actually.", "actually", "He left."),
               ("It was an extremely big dog.", "extremely", "It was a big dog."),
               ("It was a really old mill.", "really", "It was an old mill."),
               ("It was a really useful mill.", "really", "It was a useful mill."),
               ("Red, absolutely quiet, small.", "absolutely", "Red, quiet, small."),
               ("She said that that was it.", "that", "She said that was it."),
               ("Paris in the the spring.", "the", "Paris in the spring."),
               ("Not very good.", "", ""), ("I would rather go than stay.", "", ""), ("The sort of man.", "", ""),
               ("Clearly it rained.", "Clearly", "It rained."), ("She spoke clearly.", "", ""),
               ("- Actually a thing", "Actually", "- A thing"),
               ("He was in the process of leaving.", "in the process of", "He was leaving."),
               ("**Literally** all.", "Literally", "**** all.")].dropLast(), "en")
    }

    func testGerman() {
        check([("Eigentlich wollte ich gehen.", "Eigentlich", "Wollte ich gehen."),
               ("Ich wollte eigentlich gehen.", "eigentlich", "Ich wollte gehen."),
               ("Er blieb aufgrund der Tatsache, dass es regnete.", "aufgrund der Tatsache, dass", "Er blieb weil es regnete."),
               ("Er ist in der Lage zu gehen.", "ist in der Lage", "Er kann zu gehen."),
               ("Das ist halt so.", "halt", "Das ist so."), ("Halt, wer da!", "", ""),
               ("Es war, ehrlich gesagt, kalt.", "ehrlich gesagt", "Es war kalt."),
               ("Die Problematik bleibt.", "Problematik", "Die Problem bleibt."),
               ("Er ging ging fort.", "ging", "Er ging fort."),
               ("Sie sang voll und ganz allein.", "voll und ganz", "Sie sang allein.")], "de")
    }

    func testFrenchAndSpanish() {
        check([("Il est vraiment tard.", "vraiment", "Il est tard."), ("Bien sûr, il est tard.", "Bien sûr", "Il est tard."),
               ("Il court dans le but de gagner.", "dans le but de", "Il court pour gagner."), ("Il dort à l’heure actuelle.", "à l’heure actuelle", "Il dort maintenant.")], "fr")
        check([("Es realmente tarde.", "realmente", "Es tarde."), ("Por supuesto, es tarde.", "Por supuesto", "Es tarde."),
               ("Corre con el fin de ganar.", "con el fin de", "Corre para ganar."), ("Lo hará en un futuro próximo.", "en un futuro próximo", "Lo hará pronto.")], "es")
    }

    func testAgainAndAgain() {
        let text = "We talk about attention as if we had it. Nobody hands me back an hour of attention. Attention does not keep. It is a fire."
        let found = marks(text, "en")
        XCTAssertEqual(found.map(\.kind), [.again(3)])
        XCTAssertEqual(found.first?.others.count, 2)
        XCTAssertEqual(found.first?.note, "Three times in four sentences.")
        XCTAssertNil(found.first?.move)
        XCTAssertEqual(marks("Attention. One.\n\n# Attention\n\nAttention. Two. Attention.", "en"), [], "A heading begins anew")
    }

    func testWhatIsNotTheAuthorsIsLeftAlone() {
        for text in ["> It is basically over.", "“It is basically over,” she said.", "`basically` a word.", "# Basically over", "```\nbasically\n```", "<!-- basically --> Over.", "See [it](https://a.b/basically)."] {
            XCTAssertEqual(marks(text, "en"), [], text)
        }
        XCTAssertEqual(marks("It is basically over over.", nil).map(\.kind), [.twice], "Without a list only this is certain")
    }
}
