//
//  SQLiteConnection.swift
//  Aere Browser
//
//  A small wrapper over the system SQLite3 C API: open, prepared-statement cache, bound parameters,
//  row reading and transactions. Values are always bound (`?` placeholders), never interpolated into SQL.
//
//  Not thread-safe by design: one connection is confined to AereStore's serial queue (opened with
//  SQLITE_OPEN_NOMUTEX). `nonisolated` because the app's default actor isolation is MainActor and this type
//  must never run on the main actor.
//

import Foundation
import SQLite3

nonisolated enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    static func optionalText(_ value: String?) -> SQLiteValue { value.map(SQLiteValue.text) ?? .null }
    static func optionalBlob(_ value: Data?) -> SQLiteValue { value.map(SQLiteValue.blob) ?? .null }
    static func uuid(_ value: UUID) -> SQLiteValue { .text(value.uuidString) }
    static func optionalUUID(_ value: UUID?) -> SQLiteValue { value.map { .text($0.uuidString) } ?? .null }
    static func date(_ value: Date) -> SQLiteValue { .real(value.timeIntervalSince1970) }
    static func optionalDate(_ value: Date?) -> SQLiteValue { value.map(SQLiteValue.date) ?? .null }
    static func optionalReal(_ value: Double?) -> SQLiteValue { value.map(SQLiteValue.real) ?? .null }
    static func bool(_ value: Bool) -> SQLiteValue { .integer(value ? 1 : 0) }
    static func int(_ value: Int) -> SQLiteValue { .integer(Int64(value)) }
}

nonisolated struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    let sql: String?

    var description: String { "SQLite error \(code): \(message)" + (sql.map { " — \($0)" } ?? "") }
}

/// One result row; valid only inside the `query` callback.
nonisolated struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }

    func string(_ column: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: text)
    }

    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func bool(_ column: Int32) -> Bool { sqlite3_column_int64(statement, column) != 0 }
    func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: sqlite3_column_double(statement, column)) }
    func optionalDate(_ column: Int32) -> Date? { isNull(column) ? nil : date(column) }
    func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
    func uuid(_ column: Int32) -> UUID? { string(column).flatMap(UUID.init(uuidString:)) }

    func data(_ column: Int32) -> Data? {
        guard !isNull(column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: count)
    }
}

nonisolated final class SQLiteConnection {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    /// SQLITE_TRANSIENT: SQLite copies bound text/blob bytes before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(url.path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(db)
            throw SQLiteError(code: rc, message: message, sql: nil)
        }
        handle = db
        sqlite3_extended_result_codes(db, 1)
        sqlite3_busy_timeout(db, 2_000)
    }

    deinit { close() }

    /// Finalizes every cached statement and closes the database (the WAL is checkpointed by SQLite when
    /// the last connection closes).
    func close() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements.removeAll()
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
    }

    /// Rows changed by the last INSERT/UPDATE/DELETE.
    var changes: Int { handle.map { Int(sqlite3_changes($0)) } ?? 0 }

    /// Runs one or more parameterless statements (schema DDL, PRAGMAs).
    func execute(_ sql: String) throws {
        guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "database is closed", sql: sql) }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw SQLiteError(code: rc, message: message, sql: sql)
        }
    }

    /// Runs a statement that returns no rows.
    func run(_ sql: String, _ parameters: [SQLiteValue] = []) throws {
        let statement = try prepared(sql, parameters)
        defer { sqlite3_reset(statement) }
        var rc = sqlite3_step(statement)
        while rc == SQLITE_ROW { rc = sqlite3_step(statement) }
        guard rc == SQLITE_DONE else { throw error(rc, sql) }
    }

    /// Runs a query and hands each row to `row`.
    func query(_ sql: String, _ parameters: [SQLiteValue] = [], row: (SQLiteRow) throws -> Void) throws {
        let statement = try prepared(sql, parameters)
        defer { sqlite3_reset(statement) }
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                try row(SQLiteRow(statement: statement))
            } else if rc == SQLITE_DONE {
                return
            } else {
                throw error(rc, sql)
            }
        }
    }

    /// Runs a query and returns `transform` of each row, skipping rows it returns nil for.
    func rows<T>(_ sql: String, _ parameters: [SQLiteValue] = [], _ transform: (SQLiteRow) throws -> T?) throws -> [T] {
        var values: [T] = []
        try query(sql, parameters) { row in
            if let value = try transform(row) { values.append(value) }
        }
        return values
    }

    /// The first non-NULL value of the first column, as text (PRAGMA values, counts).
    func scalarString(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> String? {
        try rows(sql, parameters) { $0.string(0) }.first
    }

    /// The first row's first column as an integer (0 with no rows).
    func scalarInt(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> Int {
        try rows(sql, parameters) { $0.int(0) }.first ?? 0
    }

    /// BEGIN IMMEDIATE … COMMIT, rolled back if `body` throws.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: Statements

    private func prepared(_ sql: String, _ parameters: [SQLiteValue]) throws -> OpaquePointer {
        guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "database is closed", sql: sql) }
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        } else {
            var raw: OpaquePointer?
            let rc = sqlite3_prepare_v2(handle, sql, -1, &raw, nil)
            guard rc == SQLITE_OK, let raw else { throw error(rc, sql) }
            statements[sql] = raw
            statement = raw
        }
        let expected = Int(sqlite3_bind_parameter_count(statement))
        guard expected == parameters.count else {
            throw SQLiteError(code: SQLITE_RANGE, message: "expected \(expected) parameters, got \(parameters.count)", sql: sql)
        }
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, index)
            case .integer(let int):
                rc = sqlite3_bind_int64(statement, index, int)
            case .real(let double):
                rc = sqlite3_bind_double(statement, index, double)
            case .text(let string):
                rc = sqlite3_bind_text(statement, index, string, -1, Self.transient)
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(statement, index, 0)
                } else {
                    rc = data.withUnsafeBytes { buffer in
                        sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
                    }
                }
            }
            guard rc == SQLITE_OK else { throw error(rc, sql) }
        }
        return statement
    }

    private func error(_ code: Int32, _ sql: String?) -> SQLiteError {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "database is closed"
        return SQLiteError(code: code, message: message, sql: sql)
    }
}
