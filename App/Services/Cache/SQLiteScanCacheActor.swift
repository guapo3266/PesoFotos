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

/// One `asset_cache` row before its JSON payload is decoded.
nonisolated private struct RawCacheRow: Sendable {
    let id: String
    let modificationDate: Date?
    let resourceSignature: String
    let measuredAt: Date
    let availability: LocalAvailability
    let itemPayload: Data?
}

/// Gathers records decoded concurrently by `DispatchQueue.concurrentPerform`.
nonisolated private final class DecodedRecordCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: CachedAssetRecord]

    init(capacity: Int) {
        var initial: [String: CachedAssetRecord] = [:]
        initial.reserveCapacity(capacity)
        records = initial
    }

    func merge(_ chunk: [CachedAssetRecord]) {
        lock.withLock {
            for record in chunk {
                records[record.id] = record
            }
        }
    }

    func snapshot() -> [String: CachedAssetRecord] {
        lock.withLock { records }
    }
}

actor SQLiteScanCacheActor: AssetScanCaching {
    private let handle: SQLiteHandle
    private let encoder = JSONEncoder()

    /// Lives in Application Support: iOS purges `Caches/` precisely when storage runs low, which is
    /// when people open this app, so the previous results were lost and everything was re-measured.
    static func defaultDatabaseURL() -> URL {
        let baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("PesoFotos", isDirectory: true)
            .appendingPathComponent("scan_cache.sqlite", isDirectory: false)
    }

    /// Location used by earlier builds.
    nonisolated static func legacyDatabaseURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PesoFotos", isDirectory: true)
            .appendingPathComponent("scan_cache.sqlite", isDirectory: false)
    }

    /// Moves an existing cache (database plus its WAL/SHM side files) from `Caches/` so the first
    /// launch after updating keeps the previous results. Call before opening the database.
    nonisolated static func migrateLegacyDatabaseIfNeeded(to destination: URL) {
        let fileManager = FileManager.default
        guard let legacy = legacyDatabaseURL(),
              legacy.standardizedFileURL != destination.standardizedFileURL,
              fileManager.fileExists(atPath: legacy.path),
              !fileManager.fileExists(atPath: destination.path) else {
            return
        }
        try? fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: legacy.path + suffix)
            let target = URL(fileURLWithPath: destination.path + suffix)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.moveItem(at: source, to: target)
            }
        }
    }

    init(databaseURL: URL) throws {
        var parentDirectory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        // Rebuildable data: keep it out of iCloud/iTunes backups.
        var backupExclusion = URLResourceValues()
        backupExclusion.isExcludedFromBackup = true
        try? parentDirectory.setResourceValues(backupExclusion)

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

        // Read raw rows sequentially (cheap), then decode the JSON payloads on every core:
        // decoding is the dominant cost of a warm start with tens of thousands of cached items.
        var rows: [RawCacheRow] = []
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

            let itemPayload: Data?
            if sqlite3_column_type(statement, 5) == SQLITE_NULL {
                itemPayload = nil
            } else if let blobPointer = sqlite3_column_blob(statement, 5) {
                let blobLength = Int(sqlite3_column_bytes(statement, 5))
                itemPayload = Data(bytes: blobPointer, count: blobLength)
            } else {
                itemPayload = nil
            }

            rows.append(
                RawCacheRow(
                    id: id,
                    modificationDate: modificationDate,
                    resourceSignature: resourceSignature,
                    measuredAt: measuredAt,
                    availability: availability,
                    itemPayload: itemPayload
                )
            )
        }
        return Self.decodeRecords(rows)
    }

    /// Decodes cached rows in parallel chunks. Rows whose payload fails to decode are skipped,
    /// matching the previous sequential behaviour so they get re-measured.
    nonisolated private static func decodeRecords(_ rows: [RawCacheRow]) -> [String: CachedAssetRecord] {
        guard !rows.isEmpty else { return [:] }

        let chunkSize = 512
        let chunkCount = (rows.count + chunkSize - 1) / chunkSize
        let collector = DecodedRecordCollector(capacity: rows.count)

        DispatchQueue.concurrentPerform(iterations: chunkCount) { chunkIndex in
            let decoder = JSONDecoder()
            let lower = chunkIndex * chunkSize
            let upper = min(lower + chunkSize, rows.count)
            var decoded: [CachedAssetRecord] = []
            decoded.reserveCapacity(upper - lower)

            for row in rows[lower..<upper] {
                let item: MediaAssetItem?
                if let payload = row.itemPayload {
                    guard let decodedItem = try? decoder.decode(MediaAssetItem.self, from: payload) else {
                        continue
                    }
                    item = decodedItem
                } else {
                    item = nil
                }
                decoded.append(
                    CachedAssetRecord(
                        id: row.id,
                        modificationDate: row.modificationDate,
                        resourceSignature: row.resourceSignature,
                        measuredAt: row.measuredAt,
                        item: item,
                        availability: row.availability
                    )
                )
            }
            collector.merge(decoded)
        }

        return collector.snapshot()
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
        try Self.execute("DELETE FROM scan_meta;", on: handle.pointer)
    }

    func loadAnchor() async -> ScanAnchor? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle.pointer,
            "SELECT value FROM scan_meta WHERE key = ?;",
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        guard (try? Self.bindText(Self.anchorKey, at: 1, in: statement, db: handle.pointer)) != nil,
              sqlite3_step(statement) == SQLITE_ROW,
              let blobPointer = sqlite3_column_blob(statement, 0) else {
            return nil
        }
        let data = Data(bytes: blobPointer, count: Int(sqlite3_column_bytes(statement, 0)))
        return try? JSONDecoder().decode(ScanAnchor.self, from: data)
    }

    func saveAnchor(_ anchor: ScanAnchor?) async {
        guard let anchor, let payload = try? encoder.encode(anchor) else {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle.pointer, "DELETE FROM scan_meta WHERE key = ?;", -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                return
            }
            defer { sqlite3_finalize(statement) }
            if (try? Self.bindText(Self.anchorKey, at: 1, in: statement, db: handle.pointer)) != nil {
                _ = sqlite3_step(statement)
            }
            return
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle.pointer,
            "INSERT OR REPLACE INTO scan_meta (key, value) VALUES (?, ?);",
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else {
            return
        }
        defer { sqlite3_finalize(statement) }

        guard (try? Self.bindText(Self.anchorKey, at: 1, in: statement, db: handle.pointer)) != nil else { return }
        let bindStatus = payload.withUnsafeBytes { buffer -> Int32 in
            sqlite3_bind_blob(statement, 2, buffer.baseAddress, Int32(buffer.count), sqliteTransientDestructor)
        }
        guard bindStatus == SQLITE_OK else { return }
        _ = sqlite3_step(statement)
    }

    nonisolated private static let anchorKey = "scan_anchor"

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
        try execute(
            """
            CREATE TABLE IF NOT EXISTS scan_meta (
                key TEXT PRIMARY KEY NOT NULL,
                value BLOB NOT NULL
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
