import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    /// A single consistent read snapshot, streamed one row at a time. Binary fields are base64.
    public func exportJSON(to file: URL) async throws {
        try checkDestination(file)
        try await writer.read { db in
            try stream(file) { output in
                try output.append("{")
                for (index, table) in entities.enumerated() {
                    try output.append((index > 0 ? "," : "") + "\"\(table)\":[")
                    let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM \(table)")
                    var first = true
                    while let row = try cursor.next() {
                        if !first { try output.append(",") }
                        first = false
                        let object = try fields(row, table)
                        try output.write(contentsOf: JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
                    }
                    try output.append("]")
                }
                try output.append("}")
            }
        }
    }

    /// UTF-8, CRLF, RFC 4180. Structured payload cells contain JSON.
    public func exportCSV(to directory: URL) async throws {
        try await writer.read { [self] db in
            for table in entities {
                let target = directory.appendingPathComponent(table + ".csv")
                try checkDestination(target)
                try stream(target) { output in
                    let statement = try db.makeStatement(sql: "SELECT * FROM \(table)")
                    var columns = statement.columnNames
                    for name in ["unit", "source"] where !columns.contains(name) { columns.append(name) }
                    if table == "journal_answer" { columns.append("answer") }
                    if table == "workout" { columns += ["title", "notes"] }
                    try output.append(columns.joined(separator: ",") + "\r\n")
                    let cursor = try Row.fetchCursor(statement)
                    while let row = try cursor.next() {
                        let object = try fields(row, table)
                        try output.append(try columns.map { try csv(object[$0]) }.joined(separator: ",") + "\r\n")
                    }
                }
            }
        }
    }
}

private func stream(_ file: URL, _ write: (FileHandle) throws -> Void) throws {
    try atomicFile(file) { temporary in
        try Data().write(to: temporary)
        let output = try FileHandle(forWritingTo: temporary)
        do {
            try write(output)
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
    }
}

extension FileHandle {
    fileprivate func append(_ text: String) throws { try write(contentsOf: Data(text.utf8)) }
}

private func csv(_ value: Any?) throws -> String {
    guard let value, !(value is NSNull) else { return "" }
    if let number = value as? NSNumber { return number.stringValue }
    var text: String
    if let string = value as? String {
        text = string
    } else {
        text = String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    if text.hasPrefix("\t") || text.hasPrefix("\r") || text.hasPrefix("\n")
        || text.trimmingCharacters(in: .whitespacesAndNewlines).first.map({ "=+-@＝＋－＠".contains($0) }) == true
    {
        text = "'" + text
    }
    return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

private func iso(_ timestamp: Int64) -> String {
    instant(timestamp).ISO8601Format(.init(includingFractionalSeconds: true))
}

private func normalized(_ value: Any, key: String = "") -> Any {
    if let dictionary = value as? [String: Any] {
        return Dictionary(uniqueKeysWithValues: dictionary.map { ($0.key, normalized($0.value, key: $0.key)) })
    }
    if let array = value as? [Any] { return array.map { normalized($0) } }
    if [
        "timestamp", "start", "end", "completedAt", "updatedAt", "addedAt", "lastConnectedAt", "lastMeasurementAt",
        "batteryUpdatedAt", "birthDate", "computedAt", "bedtime", "wakeTime", "time",
    ].contains(key), let number = value as? NSNumber {
        return iso(number.int64Value)
    }
    return value
}

private func fields(_ row: Row, _ table: String) throws -> [String: Any] {
    var result: [String: Any] = [:]
    for (name, value) in row {
        switch value.storage {
        case .null: result[name] = NSNull()
        case .int64(let number):
            if ["timestamp", "minute", "start", "end", "completed"].contains(name) {
                result[name] = iso(number)
            } else if name == "day" {
                result[name] = LocalDay(ordinal: Int(number)).description
            } else {
                result[name] = number
            }
        case .double(let number): result[name] = number
        case .blob(let data): result[name] = data.base64EncodedString()
        case .string(let text):
            if name == "payload" {
                result[name] = normalized(
                    try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed))
            } else {
                result[name] = text
            }
        }
    }
    switch table {
    case "heart_rate", "heart_rate_minute": result["unit"] = "bpm"
    case "rr_run": result["unit"] = "ms"
    case "quantity", "daily_value":
        if let kind = (result["kind"] ?? result["metric"]) as? String {
            result["unit"] =
                QuantityKind(rawValue: kind)?.unit.rawValue
                ?? [
                    "sleepDuration": "min", "sleepDebt": "min", "napMinutes": "min", "workoutMinutes": "min",
                    "strengthVolume": "kg", "hrvMorning": "ms",
                    "sleepEfficiency": "fraction", "trainingLoad": "TRIMP",
                ][kind] ?? "score"
        }
    case "workout":
        let object = result["payload"] as? [String: Any]
        result["title"] = object?["title"]
        result["notes"] = object?["notes"]
    case "journal_answer":
        let answer: JournalAnswer = try decode(row["payload"])
        if case .text(let text) = answer.value { result["answer"] = text } else { result["answer"] = answer.value.numeric }
        result["source"] = SourceID.manual.rawValue
    default: break
    }
    return result
}
