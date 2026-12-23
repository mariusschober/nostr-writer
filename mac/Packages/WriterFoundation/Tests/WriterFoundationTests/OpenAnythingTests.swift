import Foundation
import Testing
@testable import WriterFoundation

struct OpenAnythingTests {
    @Test(arguments: [
        ("write 45", [Asked.session(minutes: 45, isLocked: true), .session(minutes: 45, isLocked: false), .words(450)]),
        ("Write  600", [.words(600)]), ("45", [.sentence(45)]), ("size 22", [.size(22)]), ("size 99", []), ("NIGHT", [.paper("night")]),
        ("knife", []), ("", []), ("write", []), ("write -3", []), ("45 pencils", []), ("write 45 minutes", []), ("+4", []), ("99999999999999999999", [])
    ] as [(String, [Asked])])
    func meanings(line: String, meant: [Asked]) { #expect(Asked.meanings(of: line) == meant) }

    @Test func titles() {
        #expect(Asked.meanings(of: "write 45").map(\.title) == ["Write for 45 minutes, locked", "Write for 45 minutes, gently", "Write 450 words"])
        #expect(Asked.paper("lamp").title == "Lamp"); #expect(Asked.sentence(4).title == "Go to sentence 4")
    }

    @Test func moments() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 16, minute: 5))!
        func said(_ hours: Double, twelve: Bool = false) -> String { When.said(now.addingTimeInterval(-hours * 3600), now: now, calendar: calendar, usesTwelveHours: twelve) }
        #expect(said(0.01) == "now"); #expect(said(-5) == "now"); #expect(said(1.75) == "14:20"); #expect(said(1.75, twelve: true) == "2:20 pm")
        #expect(said(15.9, twelve: true) == "12:11 am"); #expect(said(17) == "yesterday"); #expect(said(48) == "21 December"); #expect(said(24 * 376) == "12 December 2025")
    }
}
