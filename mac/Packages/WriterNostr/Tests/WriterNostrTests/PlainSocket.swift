#if os(Linux)
import Foundation
import Glibc
import WriterFoundation
@testable import WriterNostr

/// Foundation on Linux often comes without WebSockets. This one speaks just
/// enough of them to reach a relay on the same computer, for tests only.
struct PlainTransport: RelayTransport {
    func connect(to relay: RelayURL) async throws -> any RelayConnection {
        let url = try relay.asURL()
        return try PlainSocket(host: url.host() ?? "", port: UInt16(url.port ?? 80))
    }
}

private final class PlainSocket: RelayConnection, @unchecked Sendable {
    private let descriptor: Int32, reading = DispatchQueue(label: "read"), writing = DispatchQueue(label: "write")
    private var isClosed = false

    init(host: String, port: UInt16) throws {
        descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr(host)
        let isOpen = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
        guard isOpen else { throw RelayTransportError.closed }
        try write(Array("GET / HTTP/1.1\r\nHost: \(host):\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(Data(SecureRandom.bytes(16)).base64EncodedString())\r\nSec-WebSocket-Version: 13\r\n\r\n".utf8))
        var answer: [UInt8] = []
        while !answer.suffix(4).elementsEqual([13, 10, 13, 10]) { answer += try read(1) }
        guard String(decoding: answer, as: UTF8.self).contains(" 101 ") else { throw RelayTransportError.closed }
    }

    private func write(_ bytes: [UInt8]) throws {
        var at = 0
        while at < bytes.count { let count = bytes.withUnsafeBytes { Glibc.send(descriptor, $0.baseAddress! + at, bytes.count - at, Int32(MSG_NOSIGNAL)) }; guard count > 0 else { throw RelayTransportError.closed }; at += count }
    }
    private func read(_ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count), at = 0
        while at < count { let some = out.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress! + at, count - at, 0) }; guard some > 0 else { throw RelayTransportError.closed }; at += some }
        return out
    }
    private func frame(_ code: UInt8, _ words: [UInt8]) throws {
        var out: [UInt8] = [0x80 | code], count = words.count
        if count < 126 { out.append(0x80 | UInt8(count)) } else if count < 65_536 { out += [0x80 | 126, UInt8(count >> 8), UInt8(count & 255)] }
        else { var bytes: [UInt8] = []; for _ in 0..<8 { bytes.insert(UInt8(count & 255), at: 0); count >>= 8 }; out += [0x80 | 127] + bytes }
        let mask = SecureRandom.bytes(4)
        out += mask + words.enumerated().map { $1 ^ mask[$0 & 3] }
        try write(out)
    }

    func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { done in writing.async { done.resume(with: Result { try self.frame(1, Array(text.utf8)) }) } }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { done in reading.async { done.resume(with: Result { try self.message() }) } }
    }
    private func message() throws -> String {
        var whole: [UInt8] = []
        while true {
            let start = try read(2), code = start[0] & 15
            var count = Int(start[1] & 127)
            if count == 126 { count = try read(2).reduce(0) { $0 << 8 | Int($1) } } else if count == 127 { count = try read(8).reduce(0) { $0 << 8 | Int($1) } }
            let words = count > 0 ? try read(count) : []
            switch code {
            case 8: throw RelayTransportError.closed
            case 9: writing.async { try? self.frame(10, words) }
            case 10: break
            default: whole += words; if start[0] & 0x80 != 0 { return String(decoding: whole, as: UTF8.self) }
            }
        }
    }
    func close() { shutdown(descriptor, Int32(SHUT_RDWR)); reading.async { [descriptor] in guard !self.isClosed else { return }; self.isClosed = true; Glibc.close(descriptor) } }
}
#else
@testable import WriterNostr
typealias PlainTransport = WebSocketTransport
#endif
