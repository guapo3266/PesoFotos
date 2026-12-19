import Foundation
import SQLite3
import PesoFotosCore

enum SQLiteScanCacheError: Error, Sendable {
    case openFailed(code: Int32, message: String)
    case statementFailed(code: Int32, message: String)
}

nonisolated private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Owns the raw `sqlite3` handle so actor `deinit` closes cleanly under Swift 6 strict concurrency.
nonisolated private final class SQLiteHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        sqlite3_close_v2(pointer)
    }
}

actor SQLiteScanCacheActor: AssetScanCaching {
    private let handle: SQLiteHandle
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    static func defaultDatabaseURL() -> URL {
        let baseDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("PesoFotos", isDirectory: true)
            .appendingPathComponent("scan_cache.sqlite", isDirectory: false)
    }

    init(databaseURL: URL) throws {
        let parentDirectory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        var rawDB: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let openResult = sqlite3_open_v2(databaseURL.path, &rawDB, flags, nil)
        guard openResult == SQLITE_OK, let pointer = rawDB else {
            let message = rawDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let rawDB {
                sqlite3_close_v2(rawDB)
            }
            throw SQLiteScanCacheError.openFailed(code: openResult, message: message)
        }

        let handle = SQLiteHandle(pointer: pointer)
        self.handle = handle
        try Self.configureSchema(on: handle.pointer)
    }

    func loadAll() async throws -> [String: CachedAssetRecord] {
        let sql = """
        SELECT id, modification_date, resource_signature, measured_at, availability, item_json
        FROM asset_cache;
        """
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(handle.pointer, sql, -1, &statement, nil)
        guard prepareResult == SQLITE_OK, let statement else {
            throw Self.makeStatementError(code: prepareResult, db: handle.pointer)
        }
        defer { sqlite3_finalize(statement) }

        var records: [String: CachedAssetRecord] = [:]
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE {
                break
            }
            guard stepResult == SQLITE_ROW else {
                throw Self.makeStatementError(code: stepResult, db: handle.pointer)
            }

            guard let idPtr = sqlite3_column_text(statement, 0),
                  let signaturePtr = sqlite3_column_text(statement, 2),
                  let availabilityPtr = sqlite3_column_text(statement, 4) else {
                continue
            }

            let id = String(cString: idPtr)
            let modificationDate: Date?
            if sqlite3_column_type(statement, 1) == SQLITE_NULL {
                modificationDate = nil
            } else {
                modificationDate = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
            }
            let resourceSignature = String(cString: signaturePtr)
            let measuredAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
            let availabilityRaw = String(cString: availabilityPtr)
            guard let availability = LocalAvailability(rawValue: availabilityRaw) else {
                continue
            }

            let item: MediaAssetItem?
            if sqlite3_column_type(statement, 5) == SQLITE_NULL {
                item = nil
            } else if let blobPointer = sqlite3_column_blob(statement, 5) {
                let blobLength = Int(sqlite3_column_bytes(statement, 5))
                let data = Data(bytes: blobPointer, count: blobLength)
                guard let decodedItem = try? decoder.decode(MediaAssetItem.self, from: data) else {
                    continue
                }
                item = decodedItem
            } else {
                item = nil
            }

            records[id] = CachedAssetRecord(
                id: id,
                modificationDate: modificationDate,
                resourceSignature: resourceSignature,
                measuredAt: measuredAt,
                item: item,
                availability: availability
            )
        }
        return records
    }

    func upsert(_ records: [CachedAssetRecord]) async throws {
        guard !records.isEmpty else { return }

        try Self.execute("BEGIN IMMEDIATE TRANSACTION;", on: handle.pointer)
        let sql = """
        INSERT INTO asset_cache (id, modification_date, resource_signature, measured_at, availability, item_json)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            modification_date = excluded.modification_date,
            resource_signature = excluded.resource_signature,
            measured_at = excluded.measured_at,
            availability = excluded.availability,
            item_json = excluded.item_json;
        """

        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(handle.pointer, sql, -1, &statement, nil)
        guard prepareResult == SQLITE_OK, let statement else {
            try? Self.execute("ROLLBACK;", on: handle.pointer)
            throw Self.makeStatementError(code: prepareResult, db: handle.pointer)
        }
        defer { sqlite3_finalize(statement) }

        do {
            for record in records {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)

                try Self.bindText(record.id, at: 1, in: statement, db: handle.pointer)
                if let modificationDate = record.modificationDate {
                    sqlite3_bind_double(statement, 2, modificationDate.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(statement, 2)
                }
                try Self.bindText(record.resourceSignature, at: 3, in: statement, db: handle.pointer)
                sqlite3_bind_double(statement, 4, record.measuredAt.timeIntervalSince1970)
                try Self.bindText(record.availability.rawValue, at: 5, in: statement, db: handle.pointer)

                if let item = record.item {
                    let payload = try encoder.encode(item)
                    let bindStatus = payload.withUnsafeBytes { buffer -> Int32 in
                        sqlite3_bind_blob(
                            statement,
                            6,
                            buffer.baseAddress,
                            Int32(buffer.count),
                            sqliteTransientDestructor
                        )
                    }
                    guard bindStatus == SQLITE_OK else {
                        throw Self.makeStatementError(code: bindStatus, db: handle.pointer)
                    }
                } else {
                    sqlite3_bind_null(statement, 6)
                }

                let stepResult = sqlite3_step(statement)
                guard stepResult == SQLITE_DONE else {
                    throw Self.makeStatementError(code: stepResult, db: handle.pointer)
                }
            }
            try Self.execute("COMMIT;", on: handle.pointer)
        } catch {
            try? Self.execute("ROLLBACK;", on: handle.pointer)
            throw error
        }
    }

    func delete(ids: Set<String>) async throws {
        guard !ids.isEmpty else { return }

        try Self.execute("BEGIN IMMEDIATE TRANSACTION;", on: handle.pointer)
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(
            handle.pointer,
            "DELETE FROM asset_cache WHERE id = ?;",
            -1,
            &statement,
            nil
        )
        guard prepareResult == SQLITE_OK, let statement else {
            try? Self.execute("ROLLBACK;", on: handle.pointer)
            throw Self.makeStatementError(code: prepareResult, db: handle.pointer)
        }
        defer { sqlite3_finalize(statement) }

        do {
            for id in ids {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                try Self.bindText(id, at: 1, in: statement, db: handle.pointer)
                let stepResult = sqlite3_step(statement)
                guard stepResult == SQLITE_DONE else {
                    throw Self.makeStatementError(code: stepResult, db: handle.pointer)
                }
            }
            try Self.execute("COMMIT;", on: handle.pointer)
        } catch {
            try? Self.execute("ROLLBACK;", on: handle.pointer)
            throw error
        }
    }

    func clear() async throws {
        try Self.execute("DELETE FROM asset_cache;", on: handle.pointer)
    }

    private static func configureSchema(on db: OpaquePointer) throws {
        try execute("PRAGMA journal_mode=WAL;", on: db)
        try execute("PRAGMA synchronous=NORMAL;", on: db)
        try execute("PRAGMA busy_timeout=5000;", on: db)
        try execute(
            """
            CREATE TABLE IF NOT EXISTS asset_cache (
                id TEXT PRIMARY KEY NOT NULL,
                modification_date REAL,
                resource_signature TEXT NOT NULL,
                measured_at REAL NOT NULL,
                availability TEXT NOT NULL,
                item_json BLOB
            );
            """,
            on: db
        )
        try execute("PRAGMA user_version = 1;", on: db)
    }

    private static func execute(_ sql: String, on db: OpaquePointer) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errorMessage)
            throw SQLiteScanCacheError.statementFailed(code: result, message: message)
        }
    }

    private static func bindText(
        _ value: String,
        at index: Int32,
        in statement: OpaquePointer,
        db: OpaquePointer
    ) throws {
        let status = value.withCString { cString in
            sqlite3_bind_text(statement, index, cString, -1, sqliteTransientDestructor)
        }
        guard status == SQLITE_OK else {
            throw makeStatementError(code: status, db: db)
        }
    }

    private static func makeStatementError(code: Int32, db: OpaquePointer) -> SQLiteScanCacheError {
        SQLiteScanCacheError.statementFailed(code: code, message: String(cString: sqlite3_errmsg(db)))
    }
}
