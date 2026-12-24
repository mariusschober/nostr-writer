import AppKit
import AVFoundation
import NaturalLanguage
import WriterFoundation

/// Reads the text aloud with a voice of this Mac, sentence by sentence.
@MainActor
final class Reader: NSObject, @preconcurrency AVSpeechSynthesizerDelegate {
    struct Piece: Equatable { let range: Range<Int>, words: String, language: String?; var before = 0.0, after = 0.25 }

    private let voice = AVSpeechSynthesizer()
    private weak var page: PageController?
    private var pieces: [Piece] = [], place = 0, first = 0
    private var numbers: [ObjectIdentifier: Int] = [:]
    /// Where the caret was, for Esc.
    private var before = NSRange()
    private let tint = MarksView()
    /// During tests nothing is heard.
    var isSilent = false
    /// Said once: better voices can be had.
    var onPlainVoice: (() -> Void)?
    private(set) var isReading = false
    private var isResting = false

    override init() { super.init(); voice.delegate = self }

    /// From the sentence with the caret, or the selection.
    func begin(on page: PageController) {
        let selection = page.editor.selectedRange(), length = page.text.length
        if selection.length > 0 { read(selection.location..<NSMaxRange(selection), of: page); return }
        let letters = page.text.read(0..<length)
        let start = SentencePast.range(of: selection.location, in: letters)?.lowerBound ?? selection.location
        read(start..<length, of: page)
    }

    func read(_ range: Range<Int>, of page: PageController) {
        stop()
        pieces = Self.pieces(of: page.text.read(0..<page.text.length), in: range)
        guard !pieces.isEmpty else { return }
        self.page = page
        before = page.editor.selectedRange()
        isReading = true; isResting = false; place = 0; first = 0
        page.look.hidesCaret = true
        if page.editor.onKey == nil { page.editor.onKey = { [weak self] in self?.key($0) ?? false }; ownsKeys = true }
        if tint.superview !== page.editor {
            tint.frame = page.editor.bounds; tint.autoresizingMask = [.width, .height]
            page.editor.addSubview(tint, positioned: .below, relativeTo: page.editor.subviews.first)
        }
        speak(from: 0)
    }
    private var ownsKeys = false

    /// Words without their signs, addresses, code and hidden passages.
    nonisolated static func pieces(of letters: [UInt16], in range: Range<Int>) -> [Piece] {
        SpokenText.sentences(of: letters, in: range).map { one in
            Piece(range: one.range, words: one.words, language: LensWork.language(one.paragraph), before: one.isHeading ? 0.65 : 0, after: one.isHeading ? 0.9 : one.isLast ? 0.6 : 0.25)
        }
    }

    private func speak(from start: Int) {
        first = start; place = start; numbers = [:]
        show()
        guard !isSilent else { return }
        for number in start..<pieces.count {
            let piece = pieces[number], utterance = AVSpeechUtterance(string: piece.words)
            utterance.voice = Self.voice(for: piece.language)
            utterance.postUtteranceDelay = piece.after; utterance.preUtteranceDelay = number == start ? 0 : piece.before
            if number == start, utterance.voice?.quality == .default { onPlainVoice?(); onPlainVoice = nil }
            numbers[ObjectIdentifier(utterance)] = number
            kept.append(utterance)
            voice.speak(utterance)
        }
    }
    /// An utterance that is gone could leave its number to the next one.
    private var kept: [AVSpeechUtterance] = []

    /// The best installed voice of a language, and never one that is a joke.
    static func voice(for language: String?) -> AVSpeechSynthesisVoice? {
        let here = Locale.preferredLanguages, wanted = language ?? String((here.first ?? "en").prefix(2))
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(wanted) && !$0.voiceTraits.contains(.isNoveltyVoice) }
        return all.max { one, other in
            (one.quality.rawValue, here.contains(one.language) ? 1 : 0) < (other.quality.rawValue, here.contains(other.language) ? 1 : 0)
        } ?? AVSpeechSynthesisVoice(language: wanted)
    }

    private func show() {
        guard let page, pieces.indices.contains(place) else { return }
        let piece = pieces[place], paper = page.look.paper, shape = MarksView.Shape(colour: paper.mark.colour)
        page.look.bring(piece.range.lowerBound, spare: 200)
        shape.path.add(tint: page.editor.lines(of: piece.range))
        tint.show([shape])
        page.look.paint(place > 0 ? [.init(range: pieces[0].range.lowerBound..<piece.range.lowerBound, colour: paper.quiet)] : [])
    }

    // MARK: Keys

    func key(_ event: NSEvent) -> Bool {
        guard isReading, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        switch Int(event.keyCode) {
        case 36, 76: stand()
        case 49: rest()
        case 123: go(-1)
        case 124: go(1)
        case 53: cancel()
        default: stand(); return false
        }
        return true
    }

    /// Return: the caret stands before the sentence just heard.
    private func stand() {
        let spot = pieces.indices.contains(place) ? pieces[place].range.lowerBound : before.location, page = page
        stop()
        page?.editor.setSelectedRange(NSRange(location: spot, length: 0))
    }

    func cancel() {
        let page = page, before = before
        stop()
        if let page, NSMaxRange(before) <= page.text.length { page.editor.setSelectedRange(before); page.look.bring(before.location) }
    }

    private func rest() {
        isResting.toggle()
        if isResting { voice.pauseSpeaking(at: .immediate) } else { voice.continueSpeaking() }
    }

    private func go(_ by: Int) {
        let next = min(max(0, place + by), pieces.count - 1)
        kept = []; numbers = [:]
        voice.stopSpeaking(at: .immediate)
        isResting = false
        speak(from: next)
    }

    func stop() {
        guard isReading else { return }
        isReading = false; kept = []; numbers = [:]
        voice.stopSpeaking(at: .immediate)
        tint.show([]); tint.removeFromSuperview()
        if ownsKeys { page?.editor.onKey = nil; ownsKeys = false }
        page?.look.paint([]); page?.look.hidesCaret = false
        page = nil; pieces = []
        onEnd?()
    }
    var onEnd: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard let number = numbers[ObjectIdentifier(utterance)] else { return }
        place = number
        show()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if numbers[ObjectIdentifier(utterance)] == pieces.count - 1 { cancel() }
    }
}
