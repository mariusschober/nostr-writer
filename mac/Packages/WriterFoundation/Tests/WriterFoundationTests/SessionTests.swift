import Foundation
import XCTest
@testable import WriterFoundation

final class SessionTests: XCTestCase {
    private func running(_ plan: FocusPlan) -> FocusReducer {
        var reducer = FocusReducer(); let id = FocusSessionID()
        _ = reducer.send(.begin(sessionID: id, mode: plan.isLocked ? .locked : .normal, documentID: DocumentID(), goal: plan.goal, restrictions: plan.restrictions, baselineWordCount: 0, preflight: .init(), presentation: .init(priorOptionsToken: ""), recordedAtEpochSeconds: 0))
        _ = reducer.send(.intentPersisted(id))
        _ = reducer.send(.tick(monotonic: 0, isForegroundAwake: true))
        return reducer
    }

    func testTypingAGoal() {
        var plan = FocusPlan(), typed = TypedGoal()
        typed.type(3, into: &plan); XCTAssertEqual(plan.title, "3 minutes")
        typed.type(0, into: &plan); XCTAssertEqual(plan.minutes, 30)
        typed.type(5, into: &plan); XCTAssertEqual(plan.minutes, 5, "305 is too long, so a new number begins")
        typed.rest(); typed.type(0, into: &plan); XCTAssertEqual(plan.minutes, 5)
        typed.type(1, into: &plan); XCTAssertEqual(plan.title, "1 minute")
        typed.delete(from: &plan); XCTAssertFalse(plan.isPossible); XCTAssertEqual(plan.problem, "Choose between 1 and 240 minutes.")
        plan.minutes = 23; plan.step(up: true); XCTAssertEqual(plan.minutes, 25); plan.step(up: true); XCTAssertEqual(plan.minutes, 30)
        plan.minutes = 23; plan.step(up: false); XCTAssertEqual(plan.minutes, 20)
        plan.minutes = 3; plan.step(up: false); XCTAssertEqual(plan.minutes, 1)
        plan.minutes = 240; plan.step(up: true); XCTAssertEqual(plan.minutes, 240)
        plan.isWordGoal = true; plan.step(up: true); XCTAssertEqual(plan.title, "550 words"); XCTAssertEqual(plan.minutes, 240)
        XCTAssertEqual(plan.restrictions.clipboard, .blockExternalInsertion)
        plan.isLocked = false; XCTAssertEqual(plan.restrictions.clipboard, .off)
        XCTAssertEqual(try? JSONDecoder().decode(FocusPlan.self, from: JSONEncoder().encode(plan)), plan)
    }

    func testAnHourWakesTheAppAtMostOnceASecond() {
        for (width, scale) in [(1_240.0, 2.0), (3_840, 2), (760, 1)] {
            var reducer = running(FocusPlan(minutes: 60)), time = 0.0, wakes = 0, last = 0.0
            while let wait = reducer.state.nextStep(width: width, scale: scale) {
                XCTAssertGreaterThan(wait, 0)
                time += wait; wakes += 1
                _ = reducer.send(.tick(monotonic: time, isForegroundAwake: true))
                XCTAssertGreaterThan(reducer.state.burnt, last); last = reducer.state.burnt
            }
            XCTAssertEqual(reducer.state.phase, .completed)
            XCTAssertEqual(time, 3_600, accuracy: 0.01)
            XCTAssertLessThanOrEqual(wakes, 3_600)
            XCTAssertLessThanOrEqual(Double(wakes), width * scale + 2, "Only for a whole pixel")
        }
        XCTAssertNil(running(FocusPlan(isWordGoal: true)).state.nextStep(width: 1_000, scale: 2))
    }

    func testWhatIsSaid() {
        var time = running(FocusPlan(minutes: 45))
        XCTAssertEqual(time.state.remaining, "Another 45 minutes")
        _ = time.send(.tick(monotonic: 31 * 60 + 5, isForegroundAwake: true))
        _ = time.send(.updateWordProgress(currentWordCount: 204, eligibleNewWordCount: 204))
        XCTAssertEqual(time.state.remaining, "Another 14 minutes")
        XCTAssertEqual(time.state.farewell, "31 minutes, 204 words. The Mac is yours again.")
        _ = time.send(.requestEnd)
        _ = time.send(.tick(monotonic: 2_000, isForegroundAwake: true)); _ = time.send(.tick(monotonic: 2_005, isForegroundAwake: true))
        XCTAssertEqual(time.state.burnt, 31.083 / 45 / 2, accuracy: 0.001, "The line burns back")

        var words = running(FocusPlan(isWordGoal: true, words: 500))
        _ = words.send(.updateWordProgress(currentWordCount: 320, eligibleNewWordCount: 320))
        XCTAssertEqual(words.state.remaining, "Another 180 words")
        _ = words.send(.tick(monotonic: 38 * 60, isForegroundAwake: true))
        _ = words.send(.updateWordProgress(currentWordCount: 503, eligibleNewWordCount: 503))
        XCTAssertEqual(words.state.farewell, "500 words in 38 minutes. The Mac is yours again.")
        XCTAssertEqual(words.state.burnt, 1)

        var gentle = running(FocusPlan(isLocked: false, minutes: 1))
        _ = gentle.send(.tick(monotonic: 60, isForegroundAwake: true))
        XCTAssertEqual(gentle.state.farewell, "1 minute.")
    }

    func testTheSentenceComesFirst() {
        for done in ["Done.", "Really?", "“Yes.”", "*So!* ", "終わり。", "", "A line.\n"] { XCTAssertEqual(SessionPause.length(before: done), 3, done) }
        for open in ["and then", "one, ", "(a"] { XCTAssertEqual(SessionPause.length(before: open), 10, open) }
    }

    /// The number is wanted often, the text may be a book.
    func testCountingStaysWithTheParagraph() {
        let line = Array((String(repeating: "word ", count: 99) + "end\n").utf16), text = Array(repeatElement(line, count: 1_000).joined())
        var facts = TextFacts(text)
        XCTAssertEqual(facts.words, 100_000)
        var fresh = FreshWords(startingAt: facts.name), now = text
        let clock = ContinuousClock(), spent = clock.measure {
            for step in 0..<200 {
                now.insert(97, at: 250_000 + step)
                facts.edited((250_000 + step)..<(250_001 + step), delta: 1) { Array(now[$0]) }
                fresh.apply(range: (250_000 + step)..<(250_000 + step), deleted: Data(), inserted: Data([97]), isTyped: true, isReversal: false, resultingIn: facts.name)
            }
        }
        XCTAssertLessThan(spent / 200, .milliseconds(20))
        XCTAssertEqual(facts.parts(holding: fresh.ranges).count, 1)
    }
}
