import Foundation

// Wire format: https://developer.garmin.com/fit/articles/fit-protocol/fit_protocol.html
extension WorkoutReader {
    func readFIT(_ bytes: [UInt8]) throws(WorkoutFileError) {
        var start = 0
        while start < bytes.count {
            let header = Int(bytes[start])
            guard (header == 12 || header == 14), start + header <= bytes.count,
                  bytes[(start + 8)...].starts(with: ".FIT".utf8) else { throw .damaged }
            let size = bytes[(start + 4)..<(start + 8)].reversed().reduce(0) { $0 * 256 + Int($1) }
            let end = start + header + size
            var decoder = FITDecoder(bytes: bytes[(start + header)..<min(end, bytes.count)])
            var activity = FITWorkout()
            var interrupted = false
            while !decoder.bytes.isEmpty {
                do throws(WorkoutFileError) {
                    if let message = try decoder.next() {
                        guard remainingRecords > 0 else { throw .tooLarge }
                        remainingRecords -= 1
                        try activity.consume(message, reader: self)
                    }
                } catch {
                    if error == .tooLarge { throw error }
                    interrupted = true
                    break
                }
            }

            // A watch can lose power before writing the session summary or final checksum.
            let complete = !interrupted && end + 2 <= bytes.count && Self.validCRC(bytes[start..<(end + 2)])
            if !complete && activity.points.isEmpty { throw .damaged }
            try activity.finish(reader: self, complete: complete)
            start = end + 2
        }
    }

    private static let crcTable: [UInt16] = (0..<256).map { index in
        var value = UInt16(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xA001) }
        return value
    }

    private static func validCRC(_ bytes: ArraySlice<UInt8>) -> Bool {
        var crc: UInt16 = 0
        for byte in bytes { crc = (crc >> 8) ^ crcTable[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] }
        return crc == 0
    }
}

struct FITMessage {
    let number: Int
    var values: [Int: Double] = [:]

    subscript(_ field: Int) -> Double? { values[field] }

    func integer(_ field: Int) -> Int? { values[field].flatMap(Int.init(exactly:)) }

    func date(_ field: Int, reader: WorkoutReader) -> Date? {
        guard let seconds = self[field] else { return nil }
        let time = Date(timeIntervalSince1970: seconds + 631_065_600)
        return reader.validDates.contains(time) ? time : nil
    }
}

private struct FITDecoder {
    struct Field {
        let number: Int
        let size: Int
        let type: Int

        /// The message definition sets the stride, even for arrays and unknown types.
        /// Only scalar fields are of interest, so use the first complete element.
        func value(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> Double? {
            let width: Int
            switch type {
            case 0, 1, 2, 10, 13: width = 1
            case 3, 4, 11: width = 2
            case 5, 6, 8, 12: width = 4
            case 9, 14, 15, 16: width = 8
            default: return nil
            }
            guard size >= width else { return nil }
            var raw: UInt64 = 0
            for i in 0..<width {
                let index = bytes.startIndex + (bigEndian ? i : width - 1 - i)
                raw = (raw << 8) | UInt64(bytes[index])
            }
            let mask = UInt64.max >> (64 - width * 8)
            switch type {
            case 1, 3, 5, 14:
                guard raw != mask >> 1 else { return nil }
                let shift = 64 - width * 8
                return Double(Int64(bitPattern: raw << shift) >> shift)
            case 8, 9:
                let number = type == 8 ? Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw))) : Double(bitPattern: raw)
                return number.isFinite ? number : nil
            case 10, 11, 12, 16: return raw == 0 ? nil : Double(raw)
            default: return raw == mask ? nil : Double(raw)
            }
        }
    }

    struct Definition {
        let number: Int
        let bigEndian: Bool
        var fields: [Field] = []
        var developerSize = 0
    }

    var bytes: ArraySlice<UInt8>
    var definitions: [Int: Definition] = [:]
    var timestamp: Int?

    mutating func byte() throws(WorkoutFileError) -> Int {
        guard let value = bytes.popFirst() else { throw .damaged }
        return Int(value)
    }

    mutating func next() throws(WorkoutFileError) -> FITMessage? {
        let header = try byte()
        let compressed = header & 128 != 0
        let local = compressed ? (header >> 5) & 3 : header & 15
        if !compressed && header & 64 != 0 {
            _ = try byte()
            let architecture = try byte()
            guard architecture <= 1 else { throw .damaged }
            let first = try byte(), second = try byte()
            let number = architecture == 1 ? first * 256 + second : second * 256 + first
            var definition = Definition(number: number, bigEndian: architecture == 1)
            for _ in 0..<(try byte()) {
                let field = try Field(number: byte(), size: byte(), type: byte() & 31)
                guard field.size > 0 else { throw .damaged }
                definition.fields.append(field)
            }
            if header & 32 != 0 {
                for _ in 0..<(try byte()) {
                    _ = try byte()
                    definition.developerSize += try byte()
                    _ = try byte()
                }
            }
            definitions[local] = definition
            return nil
        }

        guard let definition = definitions[local] else { throw .damaged }
        var message = FITMessage(number: definition.number)
        if compressed, let previous = timestamp {
            let offset = header & 31
            message.values[253] = Double(previous + ((offset - (previous & 31)) & 31))
        }
        for field in definition.fields {
            if compressed && field.number == 253 { continue }
            guard bytes.count >= field.size else { throw .damaged }
            // Every field used by these messages fits in 32 bits, including
            // enhanced values. Ignore larger values from malformed definitions.
            if let value = field.value(bytes, bigEndian: definition.bigEndian),
               value >= Double(Int32.min), value <= Double(UInt32.max) {
                message.values[field.number] = value
            }
            bytes.removeFirst(field.size)
        }
        guard bytes.count >= definition.developerSize else { throw .damaged }
        bytes.removeFirst(definition.developerSize)
        if let seconds = message.integer(253), (0..<Int(UInt32.max)).contains(seconds) { timestamp = seconds }
        return message
    }
}
