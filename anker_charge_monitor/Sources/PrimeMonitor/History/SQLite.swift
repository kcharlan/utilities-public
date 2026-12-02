import Foundation
import SQLite3

// Adapted SQLite primitives from telltale/Sources/TelltaleCore/Store/Store.swift at 328b8ef5.
// Errors intentionally omit SQL, parameter values and paths.
enum HistoryStoreError: Error, Equatable {
    case ambiguousArtifacts, invalidDatabase, newerVersion, unavailable
    case sqlite(Int32)
}
final class HistorySQLite {
    let db: OpaquePointer
    init(path: String, flags: Int32) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else { sqlite3_close_v2(handle); throw HistoryStoreError.sqlite(result) }
        db = handle
    }
    deinit { sqlite3_close_v2(db) }
    func exec(_ sql: String) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw HistoryStoreError.sqlite(result) }
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do { let result = try body(); try exec("COMMIT"); return result }
        catch { try? exec("ROLLBACK"); throw error }
    }
}

extension HistorySQLite {
    enum Value { case text(String), number(Double), integer(Int), null }
    func statement(_ sql: String, _ values: [Value], row: ((OpaquePointer) throws -> Void)? = nil) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw HistoryStoreError.sqlite(prepared) }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let text): result = sqlite3_bind_text(statement, position, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .number(let number): result = sqlite3_bind_double(statement, position, number)
            case .integer(let number): result = sqlite3_bind_int64(statement, position, Int64(number))
            case .null: result = sqlite3_bind_null(statement, position)
            }
            guard result == SQLITE_OK else { throw HistoryStoreError.sqlite(result) }
        }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW else { throw HistoryStoreError.sqlite(result) }
            try row?(statement)
        }
    }
}
