import Foundation
import XCTest
@testable import WriterFoundation

final class SoundscapeTests: XCTestCase {
    func testEverySoundIsSafeSteadyAndSeamless() throws {
        for sound in Soundscape.allCases {
            let loop = try sound.loop()
            XCTAssertEqual(loop.left.count, loop.right.count)
            XCTAssertNotEqual(loop.left, loop.right, "\(sound) is stereo")
            for channel in [loop.left, loop.right] {
                XCTAssertTrue(channel.allSatisfy(\.isFinite))
                XCTAssertLessThanOrEqual(channel.map(abs).max()!, 0.701, "\(sound) leaves headroom")
                XCTAssertLessThan(abs(channel.reduce(0, +) / Float(channel.count)), 0.001, "\(sound) has no offset")
                // The step from the last sample to the first is no larger than steps elsewhere.
                let steps = zip(channel, channel.dropFirst()).map { abs($1 - $0) }
                XCTAssertLessThanOrEqual(abs(channel[0] - channel.last!), steps.max()! * 0.9, "\(sound) clicks where it repeats")
            }
            if let folder = ProcessInfo.processInfo.environment["NW_SOUND_OUT"] {
                var bytes = Data()
                for index in loop.left.indices { for value in [loop.left[index], loop.right[index]] { withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) } } }
                try bytes.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(sound.rawValue).f32"))
            }
        }
    }

    func testTheSameSeedGivesTheSameSound() throws {
        XCTAssertEqual(try Soundscape.tick.loop(), try Soundscape.tick.loop())
        XCTAssertNotEqual(try Soundscape.brownNoise.loop(seed: 1), try Soundscape.brownNoise.loop(seed: 2))
    }
}
