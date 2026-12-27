import Foundation
import SQLite3

/// A rebuildable, per-library cache. The legacy JSON is read once and never modified.
/// A metric-only lookup does not read, copy or unarchive the Vision payload.
final class SmartCullIndex: @unchecked Sendable {
    typealias Record = SmartCullingEngine.CachedRecord

    private let lock = NSLock()
    private let location: URL
    private let legacy: URL?
    private let limit: Int
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(location: URL, legacy: URL?, limit: Int) {
        self.location = location
        self.legacy = legacy
        self.limit = limit
    }

    deinit { if let handle { sqlite3_close_v2(handle) } }

    /// Open on demand. Browsing a new folder without a cache does no directory writes.
    private func database(create: Bool) -> OpaquePointer? {
        if let handle { return handle }
        let fm = FileManager.default
        guard create || fm.fileExists(atPath: location.path)
            || legacy.map({ fm.fileExists(atPath: $0.path) }) == true else { return nil }
        do { try fm.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { return nil }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(location.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let db = connection else {
            if let connection { sqlite3_close_v2(connection) }
            return nil
        }
        sqlite3_busy_timeout(db, 1200)
        let schema = """
        CREATE TABLE IF NOT EXISTS photos(
          path TEXT PRIMARY KEY, identity TEXT NOT NULL, metrics BLOB NOT NULL,
          feature BLOB, saved REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS photos_by_date ON photos(saved);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return nil
        }
        var version: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &version, nil) == SQLITE_OK,
              sqlite3_step(version) == SQLITE_ROW else {
            sqlite3_finalize(version)
            sqlite3_close_v2(db)
            return nil
        }
        let revision = sqlite3_column_int(version, 0)
        sqlite3_finalize(version)
        if revision == 0 {
            var imported: [String: Record] = [:]
            if let legacy, let data = try? Data(contentsOf: legacy),
               let records = try? JSONDecoder().decode([String: Record].self, from: data) {
                imported = records
            }
            guard write(imported, to: db, importing: true) else {
                sqlite3_close_v2(db)
                return nil
            }
        } else if revision != 1 {
            sqlite3_close_v2(db)
            return nil
        }
        handle = db
        return db
    }

    private static func blob(_ stmt: OpaquePointer, _ column: Int32) -> Data? {
        guard let raw = sqlite3_column_blob(stmt, column) else { return nil }
        return Data(bytes: raw, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    func records(for keys: [String], includeFeatures: Bool) -> [String: Record] {
        guard !keys.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        guard let db = database(create: false) else { return [:] }
        let sql = "SELECT identity,metrics,saved" + (includeFeatures ? ",feature" : "") + " FROM photos WHERE path=?"
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let stmt = query else { return [:] }
        let decoder = JSONDecoder()
        var result: [String: Record] = [:]
        for path in keys {
            if Task.isCancelled { break }
            sqlite3_reset(stmt)
            guard sqlite3_bind_text(stmt, 1, path, -1, Self.transient) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW,
                  let identity = sqlite3_column_text(stmt, 0), let data = Self.blob(stmt, 1),
                  let metrics = try? decoder.decode(PhotoCullMetrics.self, from: data) else { continue }
            result[path] = Record(identity: String(cString: identity), metrics: metrics,
                                  featurePrintData: includeFeatures ? Self.blob(stmt, 3) : nil,
                                  savedAt: sqlite3_column_double(stmt, 2))
        }
        return result
    }

    func commit(_ records: [String: Record]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db = database(create: true) else { return false }
        return write(records, to: db, importing: false)
    }

    private func write(_ records: [String: Record], to db: OpaquePointer, importing: Bool) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        let sql = "INSERT INTO photos(path,identity,metrics,feature,saved) VALUES(?,?,?,?,?) " +
            (importing ? "ON CONFLICT(path) DO NOTHING" : """
            ON CONFLICT(path) DO UPDATE SET identity=excluded.identity, metrics=excluded.metrics,
              feature=CASE WHEN photos.identity=excluded.identity THEN COALESCE(excluded.feature,photos.feature)
                           ELSE excluded.feature END,
              saved=excluded.saved
            """)
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let stmt = query else { return false }
        let encoder = JSONEncoder()
        func bind(_ bytes: Data, _ i: Int32) -> Bool {
            bytes.withUnsafeBytes { sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32($0.count), Self.transient) == SQLITE_OK }
        }
        for (key, entry) in records {
            sqlite3_reset(stmt)
            guard let encoded = try? encoder.encode(entry.metrics),
                  sqlite3_bind_text(stmt, 1, key, -1, Self.transient) == SQLITE_OK,
                  sqlite3_bind_text(stmt, 2, entry.identity, -1, Self.transient) == SQLITE_OK,
                  bind(encoded, 3), entry.featurePrintData.map({ bind($0, 4) }) ?? (sqlite3_bind_null(stmt, 4) == SQLITE_OK),
                  sqlite3_bind_double(stmt, 5, entry.savedAt) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else { return false }
        }
        let trim = """
        DELETE FROM photos WHERE rowid IN
          (SELECT rowid FROM photos ORDER BY saved ASC LIMIT (SELECT max(count(*) - \(limit),0) FROM photos))
        """
        guard sqlite3_exec(db, trim, nil, nil, nil) == SQLITE_OK,
              !importing || sqlite3_exec(db, "PRAGMA user_version=1", nil, nil, nil) == SQLITE_OK else { return false }
        committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
        return committed
    }
}
