import Foundation
import SQLite3

final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String) throws {
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open sqlite database"
            throw AXProbeToolError(message)
        }
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit {
        sqlite3_close(handle)
    }

    func exec(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? lastErrorMessage
            sqlite3_free(errorMessage)
            throw AXProbeToolError(message)
        }
    }

    func transaction(_ work: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try work()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func run(_ sql: String, _ bindings: [Any?] = []) throws {
        let statement = try prepare(sql, bindings)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw AXProbeToolError(lastErrorMessage)
        }
    }

    func rows(_ sql: String, _ bindings: [Any?] = []) throws -> [[String?]] {
        let statement = try prepare(sql, bindings)
        defer { sqlite3_finalize(statement) }
        var output: [[String?]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE {
                break
            }
            guard result == SQLITE_ROW else {
                throw AXProbeToolError(lastErrorMessage)
            }
            let count = sqlite3_column_count(statement)
            var row: [String?] = []
            for index in 0..<count {
                if sqlite3_column_type(statement, index) == SQLITE_NULL {
                    row.append(nil)
                } else if let text = sqlite3_column_text(statement, index) {
                    row.append(String(cString: text))
                } else {
                    row.append(nil)
                }
            }
            output.append(row)
        }
        return output
    }

    func keyValues(_ sql: String, _ bindings: [Any?] = []) throws -> [String: String] {
        let rows = try rows(sql, bindings)
        var values: [String: String] = [:]
        for row in rows {
            guard row.count >= 2, let key = row[0], let value = row[1] else { continue }
            values[key] = value
        }
        return values
    }

    private func prepare(_ sql: String, _ bindings: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw AXProbeToolError(lastErrorMessage)
        }
        for (offset, binding) in bindings.enumerated() {
            try bind(binding, to: statement, index: Int32(offset + 1))
        }
        return statement
    }

    private func bind(_ value: Any?, to statement: OpaquePointer?, index: Int32) throws {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        switch value {
        case let string as String:
            sqlite3_bind_text(statement, index, string, -1, SQLITE_TRANSIENT)
        case let int as Int:
            sqlite3_bind_int64(statement, index, sqlite3_int64(int))
        case let int32 as Int32:
            sqlite3_bind_int(statement, index, int32)
        case let int64 as Int64:
            sqlite3_bind_int64(statement, index, sqlite3_int64(int64))
        case let double as Double:
            sqlite3_bind_double(statement, index, double)
        case let float as Float:
            sqlite3_bind_double(statement, index, Double(float))
        case let bool as Bool:
            sqlite3_bind_int(statement, index, bool ? 1 : 0)
        default:
            throw AXProbeToolError("unsupported SQLite binding type: \(type(of: value))")
        }
    }

    private var lastErrorMessage: String {
        guard let handle else { return "sqlite database is closed" }
        return String(cString: sqlite3_errmsg(handle))
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
