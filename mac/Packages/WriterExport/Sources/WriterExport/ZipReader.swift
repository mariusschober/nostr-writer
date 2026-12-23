import Foundation
import ZIPFoundation

/// Reads the list and the files of a ZIP archive a stranger may have made.
/// Every offset and size is checked against the bytes that are really there,
/// because the library's own reader stops the whole app when one lies.
/// Archives beyond 4 GB (ZIP64), in several parts or with a password are refused.
struct ZipReader {
    enum Kind { case file, folder, other }

    struct Entry {
        let path: String, kind: Kind, checksum: UInt32, packedSize: Int, size: Int, isCompressed: Bool
        fileprivate let header: Int
    }

    let bytes: Data

    func entries(limit: Int) throws -> [Entry] {
        let end = try endOfList()
        let count = try number(end + 10, 2), length = try number(end + 12, 4), start = try number(end + 16, 4)
        guard try number(end + 4, 4) == 0, try number(end + 8, 2) == count, start + length <= end else { throw ArchiveError.damaged }
        guard count <= limit else { throw ArchiveError.tooLarge }
        var entries: [Entry] = [], place = start
        for _ in 0..<count {
            guard try number(place, 4) == 0x0201_4B50 else { throw ArchiveError.damaged }
            let flags = try number(place + 8, 2), method = try number(place + 10, 2)
            let packedSize = try number(place + 20, 4), size = try number(place + 24, 4)
            let isLocked = flags & 0x2041 != 0
            guard !isLocked, method == 8 || (method == 0 && packedSize == size) else { throw ArchiveError.damaged }
            let nameLength = try number(place + 28, 2)
            // Finder writes UTF-8 names without saying so.
            guard let path = String(data: try part(place + 46, nameLength), encoding: .utf8) else { throw ArchiveError.unsafePath }
            entries.append(Entry(path: path, kind: kind(path, system: try number(place + 5, 1), attributes: try number(place + 38, 4)),
                                 checksum: UInt32(try number(place + 16, 4)), packedSize: packedSize, size: size,
                                 isCompressed: method == 8, header: try number(place + 42, 4)))
            place += 46 + nameLength + (try number(place + 30, 2)) + (try number(place + 32, 2))
            guard place <= end else { throw ArchiveError.damaged }
        }
        return entries
    }

    func contents(of entry: Entry, limit: Int) throws -> Data {
        guard entry.size <= limit else { throw ArchiveError.tooLarge }
        guard try number(entry.header, 4) == 0x0403_4B50 else { throw ArchiveError.damaged }
        let start = entry.header + 30 + (try number(entry.header + 26, 2)) + (try number(entry.header + 28, 2))
        let packed = try part(start, entry.packedSize)
        var result = packed
        if entry.isCompressed {
            result = Data()
            // A stream that breaks off early would be asked for more forever.
            var isStuck = 0
            do {
                _ = try Data.decompress(size: Int64(packed.count), bufferSize: 64 * 1024, skipCRC32: true) { position, size in
                    let from = min(Int(position), packed.count), isAtEnd = from == packed.count
                    var next = packed.subdata(in: from..<min(from + size, packed.count))
                    isStuck = isAtEnd ? isStuck + 1 : 0
                    guard isStuck < 4 else { throw ArchiveError.damaged }
                    #if !canImport(Compression)
                    // Away from the Mac the library always reads a full buffer, whatever it was given.
                    next.append(Data(count: size - next.count))
                    #endif
                    return next
                } consumer: { part in
                    if !part.isEmpty { isStuck = 0 }
                    // The size in the list can lie, so the real bytes are counted.
                    guard result.count + part.count <= limit else { throw ArchiveError.tooLarge }
                    result.append(part)
                }
            } catch let error as ArchiveError { throw error } catch { throw ArchiveError.damaged }
        }
        guard result.count == entry.size, result.crc32(checksum: 0) == entry.checksum else { throw ArchiveError.damaged }
        return result
    }

    /// Only plain files and folders; links and devices are neither.
    private func kind(_ path: String, system: Int, attributes: Int) -> Kind {
        if path.hasSuffix("/") { return .folder }
        let isUnix = system == 3 || system == 19
        guard isUnix else { return attributes & 0x10 != 0 ? .folder : .file }
        switch (attributes >> 16) & 0o170000 {
        case 0o100000, 0: return .file
        case 0o040000: return .folder
        default: return .other
        }
    }

    /// The list's closing record sits at the very end, before a comment of at most 64 KB.
    private func endOfList() throws -> Int {
        guard bytes.count >= 22 else { throw ArchiveError.notAnArchive }
        for place in stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 0xFFFF), by: -1)
        where try number(place, 4) == 0x0605_4B50 && place + 22 + number(place + 20, 2) == bytes.count { return place }
        throw ArchiveError.notAnArchive
    }

    private func part(_ start: Int, _ count: Int) throws -> Data {
        guard start >= 0, count >= 0, start <= bytes.count, count <= bytes.count - start else { throw ArchiveError.damaged }
        return bytes.subdata(in: bytes.startIndex + start..<bytes.startIndex + start + count)
    }

    /// A little-endian number of up to four bytes.
    private func number(_ start: Int, _ size: Int) throws -> Int {
        guard start >= 0, start <= bytes.count - size else { throw ArchiveError.damaged }
        return (0..<size).reduce(0) { $0 | Int(bytes[bytes.startIndex + start + $1]) << (8 * $1) }
    }
}
