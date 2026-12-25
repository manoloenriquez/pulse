import Compression
import Foundation
import Testing
@testable import PulseServices

private func checksum(_ data: Data) -> [UInt8] {
    var value = UInt32.max
    for byte in data {
        value ^= UInt32(byte)
        for _ in 0..<8 { value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xEDB88320 }
    }
    return bytes(Int(~value), 4)
}

private func deflate(_ data: Data, repetitions: Int = 1) throws -> Data {
    var result = Data()
    let filter = try OutputFilter(.compress, using: .zlib) { chunk in
        if let chunk { result.append(chunk) }
    }
    for _ in 0..<repetitions { try filter.write(data) }
    try filter.finalize()
    return result
}

private func gzip(_ data: Data) throws -> Data {
    // The optional original name deliberately says nothing about the format.
    var output = Data([31, 139, 8, 8, 0, 0, 0, 0, 0, 3, 120, 0])
    output += try deflate(data)
    output += checksum(data) + bytes(data.count, 4)
    return output
}

private func zip(_ files: [Data], stored: Bool = false, payload: Data? = nil) throws -> Data {
    var output = Data(), directory = Data()
    for (i, file) in files.enumerated() {
        let compressed = try payload ?? (stored ? file : deflate(file))
        let name = Array("entry\(i).txt".utf8)
        var fields: [UInt8] = [20, 0, 0, 0, stored ? 0 : 8, 0, 0, 0, 0, 0]
        fields += checksum(file)
        fields += bytes(compressed.count, 4) + bytes(file.count, 4)
        fields += bytes(name.count, 2) + [0, 0]
        directory += [80, 75, 1, 2, 20, 0] + fields
        directory += [UInt8](repeating: 0, count: 10) + bytes(output.count, 4) + name
        output += [80, 75, 3, 4] + fields + name
        output += compressed
    }
    let offset = output.count
    output += directory
    output += [80, 75, 5, 6, 0, 0, 0, 0] + bytes(files.count, 2) + bytes(files.count, 2)
    output += bytes(directory.count, 4) + bytes(offset, 4) + [0, 0]
    return output
}

struct WorkoutFileArchiveTests {
    @Test func `archives use contents and preserve time order across members`() throws {
        for stored in [true, false] {
            let archive = try zip([tcxFile, gpxFile, runFile(), Data("unrelated".utf8)], stored: stored)
            #expect(try decode(archive).map(\.workout.activity) == [.trailRun, .trailRun, .cycling])
        }
        for file in [runFile(), gpxFile, tcxFile] {
            let compressed = try gzip(file)
            #expect(try decode(compressed).count == 1)
            #expect(try decode(zip([compressed])).count == 1)
        }
        #expect(throws: WorkoutFileError.unsupported) { try decode(zip([zip([runFile()])])) }
        #expect(throws: WorkoutFileError.tooLarge) { try decode(zip(Array(repeating: Data(), count: 101), stored: true)) }
        #expect(throws: WorkoutFileError.tooLarge) { try decode(zip(Array(repeating: runFile(), count: 21))) }
    }

    @Test func `one broken member does not cost the others`() throws {
        let broken = Data(runFile().prefix(30))
        let contents = try WorkoutFile.read(zip([gpxFile, broken, tcxFile]), timeZone: .gmt)
        #expect(contents.workouts.map(\.workout.activity) == [.trailRun, .cycling])
        #expect(contents.unreadable == 1)
        #expect(throws: WorkoutFileError.damaged) { try decode(zip([broken, broken])) }
    }

    @Test func `inflation stops even if the directory promises only one byte`() throws {
        let compressed = try deflate(Data(repeating: 0, count: 1_048_576), repetitions: 129)
        let archive = try zip([Data([0])], payload: compressed)
        #expect(throws: WorkoutFileError.tooLarge) { try decode(archive) }
    }

    @Test func `seeded mutations and truncations cannot break the decoder`() throws {
        let inputs = [runFile(), gpxFile, tcxFile, try gzip(runFile()), try zip([gpxFile, runFile()])]
        var state: UInt64 = 0x72492A
        func random(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Int((state >> 32) % UInt64(bound))
        }
        for i in 0..<5000 {
            var data = inputs[i % inputs.count]
            for _ in 0...random(3) { data[random(data.count)] ^= UInt8(random(255) + 1) }
            if random(3) == 0 { data.removeLast(random(data.count)) }
            if let items = try? decode(data) {
                #expect(!items.isEmpty && items.count <= 20)
                #expect(items.allSatisfy { $0.workout.end > $0.workout.start })
            }
        }
    }
}
