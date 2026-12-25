import Compression
import Foundation

extension WorkoutReader {
    func readGzip(_ data: Data) throws(WorkoutFileError) {
        guard data.count >= 18, data[2] == 8, data[3] & 0xE0 == 0 else { throw .damaged }
        let flags = data[3], trailer = data.count - 8
        var cursor = 10
        if flags & 4 != 0 { cursor += 2 + (try data.word(cursor)) }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            guard cursor < trailer, let zero = data[cursor..<trailer].firstIndex(of: 0) else { throw .damaged }
            cursor = zero + 1
        }
        if flags & 2 != 0 { cursor += 2 }
        guard cursor < trailer else { throw .damaged }
        let output = try inflate(data[cursor..<trailer])
        guard try output.count == data.long(trailer + 4), try output.checksum == data.long(trailer) else { throw .damaged }
        try read(output, container: .gzip)
    }

    // Use the central directory so entries written with a trailing data descriptor work too.
    // Names and paths never leave the archive, even for stored entries.
    func readZIP(_ data: Data) throws(WorkoutFileError) {
        guard data.count >= 22 else { throw .damaged }
        var end = data.count - 22
        let earliest = max(0, end - 65_535)
        while end >= earliest {
            if try data.long(end) == 0x06054B50, try end + 22 + data.word(end + 20) == data.count { break }
            end -= 1
        }
        guard end >= earliest else { throw .damaged }
        let count = try data.word(end + 10)
        guard count <= 100 else { throw .tooLarge }
        let directory = try data.long(end + 16)
        guard try data.long(end + 4) == 0, try data.word(end + 8) == count,
              try directory + data.long(end + 12) == end else { throw .damaged }
        var entry = directory
        var problem: WorkoutFileError?
        for _ in 0..<count {
            let kept = items.count
            do throws(WorkoutFileError) {
                guard entry + 46 <= end, try data.long(entry) == 0x02014B50 else { throw .damaged }
                try readMember(at: entry, before: directory, of: data)
            } catch {
                guard error != .tooLarge else { throw error }
                // One broken file does not take the good ones with it.
                items.removeSubrange(kept...)
                unreadable += 1
                problem = problem ?? error
            }
            guard entry + 46 <= end else { break }
            entry += try 46 + data.word(entry + 28) + data.word(entry + 30) + data.word(entry + 32)
        }
        if entry != end { problem = problem ?? .damaged }
        if items.isEmpty, let problem { throw problem }
    }

    private func readMember(at entry: Int, before directory: Int, of data: Data) throws(WorkoutFileError) {
        let flags = try data.word(entry + 8), method = try data.word(entry + 10)
        let compressed = try data.long(entry + 20), original = try data.long(entry + 24)
        let local = try data.long(entry + 42)
        guard flags & 1 == 0, method == 0 || method == 8 else { throw .unsupported }
        guard local + 30 <= directory, try data.long(local) == 0x04034B50,
              try data.word(local + 8) == method, try data.word(local + 6) == flags else { throw .damaged }
        let start = try local + 30 + data.word(local + 26) + data.word(local + 28)
        guard start + compressed <= directory else { throw .damaged }
        let bytes = data[start..<(start + compressed)]
        let output: Data
        if method == 0 {
            guard compressed <= remainingBytes else { throw .tooLarge }
            remainingBytes -= compressed
            output = Data(bytes)
        } else {
            output = try inflate(bytes)
        }
        guard output.count == original, try output.checksum == data.long(entry + 16) else { throw .damaged }
        try read(output, container: .zip)
    }

    private func inflate(_ bytes: Data) throws(WorkoutFileError) -> Data {
        var cursor = bytes.startIndex
        var result = Data()
        do {
            let stream = try InputFilter<Data>(.decompress, using: .zlib) { size in
                guard cursor < bytes.endIndex else { return nil }
                let end = min(cursor + size, bytes.endIndex)
                defer { cursor = end }
                return bytes[cursor..<end]
            }
            while let chunk = try stream.readData(ofLength: 65_536), !chunk.isEmpty {
                guard chunk.count <= remainingBytes else { throw WorkoutFileError.tooLarge }
                remainingBytes -= chunk.count
                result.append(chunk)
            }
        } catch let problem as WorkoutFileError {
            throw problem
        } catch {
            throw .damaged
        }
        return result
    }
}

private extension Data {
    func word(_ index: Int) throws(WorkoutFileError) -> Int {
        guard index >= startIndex, index + 2 <= endIndex else { throw .damaged }
        return Int(self[index]) + Int(self[index + 1]) * 256
    }

    func long(_ index: Int) throws(WorkoutFileError) -> Int {
        try word(index) + word(index + 2) * 65_536
    }

    static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xEDB88320) }
        return value
    }

    var checksum: Int {
        var crc = UInt32.max
        for byte in self { crc = (crc >> 8) ^ Self.crcTable[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] }
        return Int(~crc)
    }
}
