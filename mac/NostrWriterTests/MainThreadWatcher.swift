import Darwin
import Foundation

/// Looks every few milliseconds at what the main thread is doing and prints
/// where the time went, to find the reason for a pause. Only for tests.
final class MainThreadWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var stacks: [[UInt]] = []
    private var isDone = false

    @MainActor
    init() {
        #if arch(arm64)
        let main = pthread_mach_thread_np(pthread_self())
        let thread = Thread { [self] in
            // Nothing may be allocated while the main thread stands still: it
            // could hold the lock that memory comes from.
            let deepest = 160
            let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: deepest)
            defer { buffer.deallocate() }
            while !lock.withLock({ isDone }) {
                usleep(4_000)
                let count = Self.look(at: main, into: buffer, deepest: deepest)
                let stack = Array(UnsafeBufferPointer(start: buffer, count: count))
                lock.withLock { stacks.append(stack) }
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        #endif
    }

    #if arch(arm64)
    private static func look(at thread: thread_act_t, into buffer: UnsafeMutablePointer<UInt>, deepest: Int) -> Int {
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
        defer { _ = thread_resume(thread) }
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &size) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        // Return addresses carry a signature in their upper bits.
        let address: UInt = 0x0000_7FFF_FFFF_FFFF
        buffer[0] = UInt(state.__pc) & address
        var count = 1, frame = UInt(state.__fp) & address
        while count < deepest, frame != 0, frame % 8 == 0, let pointer = UnsafePointer<UInt>(bitPattern: frame) {
            buffer[count] = pointer[1] & address
            count += 1
            let next = pointer[0] & address
            guard next > frame else { break }
            frame = next
        }
        return count
    }
    #endif

    /// Prints every step of the way that took at least 40 ms in all.
    func report() {
        let all: [[UInt]] = lock.withLock { isDone = true; return stacks }
        let names = Self.names(of: Set(all.joined()))
        print("SAMPLE looks=\(all.count)")
        func show(_ rest: [ArraySlice<String>], _ depth: Int) {
            var groups: [String: [ArraySlice<String>]] = [:]
            for stack in rest { if let last = stack.last { groups[last, default: []].append(stack.dropLast()) } }
            for (step, inner) in groups.sorted(by: { $0.value.count > $1.value.count }) where inner.count >= 10 {
                print("SAMPLE \(depth) \(inner.count) \(step.prefix(190))")
                show(inner, depth + 1)
            }
        }
        show(all.compactMap { stack in
            let steps = stack.map { names[$0] ?? "0x" + String($0, radix: 16) }
            // From the text view inwards, or from the run loop for what a key sets off later.
            guard let top = steps.lastIndex(where: { $0.contains("insertText") }) ?? steps.lastIndex(where: { $0.contains("CFRunLoopRun") }) else { return nil }
            return steps[...top]
        }, 0)
    }

    /// Apple's own tool also knows the names that system libraries keep to themselves.
    private static func names(of addresses: Set<UInt>) -> [UInt: String] {
        let sorted = addresses.sorted()
        let list = FileManager.default.temporaryDirectory.appending(path: "addresses-\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        let tool = Process(), output = Pipe()
        tool.executableURL = URL(filePath: "/usr/bin/atos")
        tool.arguments = ["-p", "\(ProcessInfo.processInfo.processIdentifier)", "-f", list.path]
        tool.standardOutput = output; tool.standardError = FileHandle.nullDevice
        do {
            try Data(sorted.map { "0x" + String($0, radix: 16) }.joined(separator: "\n").utf8).write(to: list)
            try tool.run()
            let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            tool.waitUntilExit()
            let lines = text.split(separator: "\n").map(String.init)
            guard lines.count == sorted.count else { print("SAMPLE names=\(lines.count) of \(sorted.count)"); return [:] }
            // Steps in the same function belong together, whatever the line.
            return Dictionary(uniqueKeysWithValues: zip(sorted, lines.map { $0.components(separatedBy: ") + ")[0].components(separatedBy: ") (")[0] }))
        } catch { print("SAMPLE \(error)"); return [:] }
    }
}
