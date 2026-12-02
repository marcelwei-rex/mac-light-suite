import Foundation
import SQLite3
import ScannerKit
import Darwin

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public let sql: String

    public var description: String { "SQLite \(code): \(message) [\(sql)]" }
}

public struct ChangeBatch {
    public var upserts: [Entry]
    public var deletes: [UInt64]

    public init(upserts: [Entry] = [], deletes: [UInt64] = []) {
        self.upserts = upserts
        self.deletes = deletes
    }

    public var isEmpty: Bool { upserts.isEmpty && deletes.isEmpty }
}

public struct RootRecord: Sendable, Equatable {
    public var id: UInt64
    public var volumeSeq: UInt8
    public var path: String
    public var priority: Int
    public var readable: Bool
}

/// SQLite 存储层：单写者，WAL，`synchronous=NORMAL`。
/// `entries.id` 是条目身份；`fileid` 只是卷内对象标识（硬链接可重复）。
public final class IndexStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    public init(path: String, readOnly: Bool = false) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let handle { sqlite3_close(handle) }
            throw SQLiteError(code: rc, message: msg, sql: "open \(path)")
        }
        db = handle
        sqlite3_busy_timeout(handle, 5_000)
        if !readOnly {
            try exec("PRAGMA journal_mode=WAL;")
            try exec("PRAGMA synchronous=NORMAL;")
            try exec("PRAGMA foreign_keys=ON;")
        }
    }

    deinit { close() }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        if let db { sqlite3_close(db) }
        db = nil
    }

    // MARK: - 基础执行

    private func exec(_ sql: String) throws {
        guard let db else { throw SQLiteError(code: -1, message: "closed", sql: sql) }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw SQLiteError(code: sqlite3_errcode(db), message: msg, sql: sql)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw SQLiteError(code: -1, message: "closed", sql: sql) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)), sql: sql)
        }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64) {
        sqlite3_bind_int64(stmt, index, value)
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private var lastInsertRowID: Int64 {
        guard let db else { return 0 }
        return sqlite3_last_insert_rowid(db)
    }

    // MARK: - Schema

    public func migrate() throws {
        lock.lock(); defer { lock.unlock() }
        try exec("""
        CREATE TABLE IF NOT EXISTS entries (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          parent_id  INTEGER NOT NULL,
          name_raw   TEXT    NOT NULL,
          name_key   TEXT    NOT NULL,
          kind       INTEGER NOT NULL,
          size       INTEGER NOT NULL DEFAULT 0,
          mtime_ns   INTEGER NOT NULL DEFAULT 0,
          ctime_ns   INTEGER NOT NULL DEFAULT 0,
          flags      INTEGER NOT NULL DEFAULT 0,
          fileid     INTEGER NOT NULL DEFAULT 0,
          volume_seq INTEGER NOT NULL DEFAULT 0,
          gen        INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_entries_parent ON entries(parent_id);
        CREATE INDEX IF NOT EXISTS idx_entries_key ON entries(name_key);
        CREATE INDEX IF NOT EXISTS idx_entries_fileid ON entries(volume_seq, fileid);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_entries_name ON entries(parent_id, name_raw);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_entries_dirfile ON entries(volume_seq, fileid) WHERE kind = 1;

        CREATE TABLE IF NOT EXISTS roots (
          entry_id INTEGER PRIMARY KEY,
          volume_seq INTEGER NOT NULL,
          path TEXT NOT NULL,
          priority INTEGER NOT NULL DEFAULT 1,
          generation INTEGER NOT NULL DEFAULT 0,
          readable INTEGER NOT NULL DEFAULT 1,
          state INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS volumes (
          id INTEGER PRIMARY KEY,
          uuid TEXT UNIQUE,
          mount_point TEXT NOT NULL DEFAULT '',
          fs_type TEXT NOT NULL DEFAULT '',
          fevents_uuid TEXT,
          last_event_id INTEGER NOT NULL DEFAULT 0,
          state INTEGER NOT NULL DEFAULT 0
        );

        CREATE UNIQUE INDEX IF NOT EXISTS idx_roots_path ON roots(path);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        """)
        if try meta("schema_version") == nil {
            try setMeta("schema_version", "1")
            try setMeta("generation", "0")
        }
    }

    // MARK: - 事务

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try exec("COMMIT;")
            return value
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    // MARK: - 根

    @discardableResult
    public func upsertRoot(path: String, volumeSeq: UInt8, priority: Int) throws -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let existing = try rootID(path: path) { return existing }
        let name = (path as NSString).lastPathComponent
        let insertEntry = try prepare("""
        INSERT INTO entries (parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq, gen)
        VALUES (0, ?, ?, 1, 0, 0, 0, 0, 0, ?, 0);
        """)
        defer { sqlite3_finalize(insertEntry) }
        bind(insertEntry, 1, name.isEmpty ? path : name)
        bind(insertEntry, 2, normalizeKey(name.isEmpty ? path : name))
        bind(insertEntry, 3, Int64(volumeSeq))
        guard sqlite3_step(insertEntry) == SQLITE_DONE else {
            throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "upsertRoot/entry")
        }
        let entryID = UInt64(lastInsertRowID)
        let insertRoot = try prepare("INSERT INTO roots (entry_id, volume_seq, path, priority, generation, readable, state) VALUES (?, ?, ?, ?, 0, 1, 0);")
        defer { sqlite3_finalize(insertRoot) }
        bind(insertRoot, 1, Int64(entryID))
        bind(insertRoot, 2, Int64(volumeSeq))
        bind(insertRoot, 3, path)
        bind(insertRoot, 4, Int64(priority))
        guard sqlite3_step(insertRoot) == SQLITE_DONE else {
            throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "upsertRoot/root")
        }
        return entryID
    }

    public func rootID(path: String) throws -> UInt64? {
        let stmt = try prepare("SELECT entry_id FROM roots WHERE path = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, path)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return UInt64(sqlite3_column_int64(stmt, 0))
    }

    public func roots() throws -> [RootRecord] {
        let stmt = try prepare("SELECT entry_id, volume_seq, path, priority, readable FROM roots ORDER BY priority, entry_id;")
        defer { sqlite3_finalize(stmt) }
        var out: [RootRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                RootRecord(
                    id: UInt64(sqlite3_column_int64(stmt, 0)),
                    volumeSeq: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 1)),
                    path: String(cString: sqlite3_column_text(stmt, 2)),
                    priority: Int(sqlite3_column_int64(stmt, 3)),
                    readable: sqlite3_column_int64(stmt, 4) != 0
                )
            )
        }
        return out
    }

    // MARK: - 写入

    @discardableResult
    public func beginDirectory(
        parentID: UInt64,
        name: String,
        fileID: UInt64,
        volumeSeq: UInt8,
        path: String,
        generation: UInt64
    ) throws -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if fileID != 0,
           let existing = try directoryID(volumeSeq: volumeSeq, fileID: fileID) {
            let update = try prepare("UPDATE entries SET parent_id = ?, name_raw = ?, name_key = ?, gen = ? WHERE id = ?;")
            defer { sqlite3_finalize(update) }
            bind(update, 1, Int64(parentID))
            bind(update, 2, name)
            bind(update, 3, normalizeKey(name))
            bind(update, 4, Int64(generation))
            bind(update, 5, Int64(existing))
            sqlite3_step(update)
            return existing
        }
        let insert = try prepare("""
        INSERT INTO entries (parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq, gen)
        VALUES (?, ?, ?, 1, 0, 0, 0, 0, ?, ?, ?);
        """)
        defer { sqlite3_finalize(insert) }
        bind(insert, 1, Int64(parentID))
        bind(insert, 2, name)
        bind(insert, 3, normalizeKey(name))
        bind(insert, 4, Int64(bitPattern: fileID))
        bind(insert, 5, Int64(volumeSeq))
        bind(insert, 6, Int64(generation))
        guard sqlite3_step(insert) == SQLITE_DONE else {
            throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "beginDirectory")
        }
        return UInt64(lastInsertRowID)
    }

    private func directoryID(volumeSeq: UInt8, fileID: UInt64) throws -> UInt64? {
        let stmt = try prepare("SELECT id FROM entries WHERE volume_seq = ? AND fileid = ? AND kind = 1 LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(volumeSeq))
        bind(stmt, 2, Int64(bitPattern: fileID))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return UInt64(sqlite3_column_int64(stmt, 0))
    }

    public func addEntries(_ entries: [ScannedEntry], parentID: UInt64, generation: UInt64) throws {
        guard !entries.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare("""
        INSERT INTO entries (parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq, gen)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)
        ON CONFLICT(parent_id, name_raw) DO UPDATE SET
          name_key = excluded.name_key, kind = excluded.kind, size = excluded.size,
          mtime_ns = excluded.mtime_ns, ctime_ns = excluded.ctime_ns, flags = excluded.flags,
          gen = excluded.gen;
        """)
        defer { sqlite3_finalize(stmt) }
        for e in entries {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bind(stmt, 1, Int64(parentID))
            bind(stmt, 2, e.name)
            bind(stmt, 3, normalizeKey(e.name))
            bind(stmt, 4, Int64(e.kind.rawValue))
            bind(stmt, 5, e.size)
            bind(stmt, 6, e.mtimeNS)
            bind(stmt, 7, e.ctimeNS)
            bind(stmt, 8, Int64(e.flags))
            bind(stmt, 9, Int64(generation))
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "addEntries")
            }
        }
    }

    /// 目录枚举完成：删除本代次未见的旧子项（先级联删子树）。
    public func endDirectory(_ id: UInt64, generation: UInt64, complete: Bool) throws {
        guard complete else { return }
        lock.lock(); defer { lock.unlock() }
        let stale = try prepare("SELECT id, kind FROM entries WHERE parent_id = ? AND gen < ?;")
        var children: [(UInt64, Int64)] = []
        defer { sqlite3_finalize(stale) }
        bind(stale, 1, Int64(id))
        bind(stale, 2, Int64(generation))
        while sqlite3_step(stale) == SQLITE_ROW {
            children.append((UInt64(sqlite3_column_int64(stale, 0)), sqlite3_column_int64(stale, 1)))
        }
        for (childID, kind) in children where kind == 1 {
            try deleteSubtreeLocked(childID)
        }
        let del = try prepare("DELETE FROM entries WHERE parent_id = ? AND gen < ?;")
        defer { sqlite3_finalize(del) }
        bind(del, 1, Int64(id))
        bind(del, 2, Int64(generation))
        sqlite3_step(del)
    }

    public func deleteEntry(id: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        let del = try prepare("DELETE FROM entries WHERE id = ?;")
        defer { sqlite3_finalize(del) }
        bind(del, 1, Int64(id))
        sqlite3_step(del)
    }

    public func deleteSubtree(_ id: UInt64, limit: Int = 10_000) throws {
        lock.lock(); defer { lock.unlock() }
        try deleteSubtreeLocked(id)
    }

    private func deleteSubtreeLocked(_ id: UInt64) throws {
        var pending: [UInt64] = [id]
        var all: [UInt64] = []
        while let current = pending.popLast() {
            all.append(current)
            let children = try prepare("SELECT id FROM entries WHERE parent_id = ?;")
            bind(children, 1, Int64(current))
            while sqlite3_step(children) == SQLITE_ROW {
                pending.append(UInt64(sqlite3_column_int64(children, 0)))
            }
            sqlite3_finalize(children)
        }
        let del = try prepare("DELETE FROM entries WHERE id = ?;")
        defer { sqlite3_finalize(del) }
        for item in all {
            sqlite3_reset(del)
            bind(del, 1, Int64(item))
            sqlite3_step(del)
        }
    }

    /// 通用 upsert / 删除（供 Engine 的事件处理使用）。
    public func apply(_ batch: ChangeBatch, generation: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        for id in batch.deletes {
            try deleteSubtreeLocked(id)
        }
        for e in batch.upserts {
            let sql: String
            if e.id == 0 {
                sql = """
                INSERT INTO entries (parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq, gen)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(parent_id, name_raw) DO UPDATE SET
                  name_key = excluded.name_key, kind = excluded.kind, size = excluded.size,
                  mtime_ns = excluded.mtime_ns, ctime_ns = excluded.ctime_ns, flags = excluded.flags,
                  gen = excluded.gen;
                """
            } else {
                sql = """
                INSERT INTO entries (id, parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq, gen)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  parent_id = excluded.parent_id, name_raw = excluded.name_raw, name_key = excluded.name_key,
                  kind = excluded.kind, size = excluded.size, mtime_ns = excluded.mtime_ns,
                  ctime_ns = excluded.ctime_ns, flags = excluded.flags, gen = excluded.gen;
                """
            }
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var i: Int32 = 1
            if e.id != 0 { bind(stmt, i, Int64(e.id)); i += 1 }
            bind(stmt, i, Int64(e.parentID)); i += 1
            bind(stmt, i, e.nameRaw); i += 1
            bind(stmt, i, e.nameKey); i += 1
            bind(stmt, i, Int64(e.kind.rawValue)); i += 1
            bind(stmt, i, e.size); i += 1
            bind(stmt, i, e.mtimeNS); i += 1
            bind(stmt, i, e.ctimeNS); i += 1
            bind(stmt, i, Int64(e.flags)); i += 1
            bind(stmt, i, Int64(bitPattern: e.fileID)); i += 1
            bind(stmt, i, Int64(e.volumeSeq)); i += 1
            bind(stmt, i, Int64(generation))
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "apply")
            }
        }
    }

    // MARK: - 读取

    public func count() throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM entries;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    public func entry(_ id: UInt64) throws -> Entry? {
        let stmt = try prepare(Self.entrySelect + " WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(id))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.entry(from: stmt)
    }

    public func entryView(ids: [UInt64]) throws -> [Entry] {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let stmt = try prepare(Self.entrySelect + " WHERE id IN (\(marks));")
        defer { sqlite3_finalize(stmt) }
        for (i, id) in ids.enumerated() {
            bind(stmt, Int32(i + 1), Int64(id))
        }
        var out: [Entry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(Self.entry(from: stmt))
        }
        return out
    }

    /// 快照构建用：按 id 顺序流式读取。
    public func snapshotRows() throws -> [(id: UInt64, parent: UInt64, key: String, kind: EntryKind, size: Int64, mtimeSec: Int64, flags: UInt32)] {
        let stmt = try prepare("SELECT id, parent_id, name_key, kind, size, mtime_ns, flags FROM entries ORDER BY id;")
        defer { sqlite3_finalize(stmt) }
        var out: [(UInt64, UInt64, String, EntryKind, Int64, Int64, UInt32)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((
                UInt64(sqlite3_column_int64(stmt, 0)),
                UInt64(sqlite3_column_int64(stmt, 1)),
                String(cString: sqlite3_column_text(stmt, 2)),
                EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 3))) ?? .other,
                sqlite3_column_int64(stmt, 4),
                sqlite3_column_int64(stmt, 5) / 1_000_000_000,
                UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 6))
            ))
        }
        return out
    }

    /// 全量扫描后清理本轮没碰到的旧条目（根除外）。
    @discardableResult
    public func deleteStale(generation: UInt64) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare("DELETE FROM entries WHERE gen < ? AND parent_id <> 0;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(generation))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteError(code: sqlite3_errcode(db!), message: String(cString: sqlite3_errmsg(db!)), sql: "deleteStale")
        }
        return Int(sqlite3_changes(db!))
    }

    public func childID(parentID: UInt64, nameRaw: String) throws -> UInt64? {
        let stmt = try prepare("SELECT id FROM entries WHERE parent_id = ? AND name_raw = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(parentID))
        bind(stmt, 2, nameRaw)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return UInt64(sqlite3_column_int64(stmt, 0))
    }

    public func childMeta(parentID: UInt64, nameRaw: String) throws -> ChildSnapshot? {
        let stmt = try prepare("SELECT id, name_raw, name_key, kind, size, mtime_ns, flags FROM entries WHERE parent_id = ? AND name_raw = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(parentID))
        bind(stmt, 2, nameRaw)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return ChildSnapshot(
            id: UInt64(sqlite3_column_int64(stmt, 0)),
            nameRaw: String(cString: sqlite3_column_text(stmt, 1)),
            nameKey: String(cString: sqlite3_column_text(stmt, 2)),
            kind: EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 3))) ?? .other,
            size: sqlite3_column_int64(stmt, 4),
            mtimeNS: sqlite3_column_int64(stmt, 5),
            flags: UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 6))
        )
    }

    public struct ChildSnapshot: Sendable {
        public var id: UInt64
        public var nameRaw: String
        public var nameKey: String
        public var kind: EntryKind
        public var size: Int64
        public var mtimeNS: Int64
        public var flags: UInt32
    }

    public func childrenFull(parentID: UInt64) throws -> [ChildSnapshot] {
        let stmt = try prepare("SELECT id, name_raw, name_key, kind, size, mtime_ns, flags FROM entries WHERE parent_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(parentID))
        var out: [ChildSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                ChildSnapshot(
                    id: UInt64(sqlite3_column_int64(stmt, 0)),
                    nameRaw: String(cString: sqlite3_column_text(stmt, 1)),
                    nameKey: String(cString: sqlite3_column_text(stmt, 2)),
                    kind: EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 3))) ?? .other,
                    size: sqlite3_column_int64(stmt, 4),
                    mtimeNS: sqlite3_column_int64(stmt, 5),
                    flags: UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 6))
                )
            )
        }
        return out
    }

    public func childrenLite(parentID: UInt64) throws -> [(UInt64, EntryLite)] {
        let stmt = try prepare("SELECT id, name_key, kind, size, mtime_ns, flags FROM entries WHERE parent_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(parentID))
        var out: [(UInt64, EntryLite)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = UInt64(sqlite3_column_int64(stmt, 0))
            let lite = EntryLite(
                key: String(cString: sqlite3_column_text(stmt, 1)),
                kind: EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 2))) ?? .other,
                size: sqlite3_column_int64(stmt, 3),
                mtimeSec: sqlite3_column_int64(stmt, 4) / 1_000_000_000,
                flags: UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 5))
            )
            out.append((id, lite))
        }
        return out
    }

    /// 供冷启动和 CLI 补齐快照之后新增的条目（利用主键范围扫描，毫秒级）。
    public func entriesAfter(id afterID: UInt64) throws -> [(UInt64, EntryLite)] {
        let stmt = try prepare("SELECT id, name_key, kind, size, mtime_ns, flags FROM entries WHERE id > ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(afterID))
        var out: [(UInt64, EntryLite)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = UInt64(sqlite3_column_int64(stmt, 0))
            let lite = EntryLite(
                key: String(cString: sqlite3_column_text(stmt, 1)),
                kind: EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 2))) ?? .other,
                size: sqlite3_column_int64(stmt, 3),
                mtimeSec: sqlite3_column_int64(stmt, 4) / 1_000_000_000,
                flags: UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 5))
            )
            out.append((id, lite))
        }
        return out
    }

    public func childIDs(parentID: UInt64) throws -> [UInt64] {
        let stmt = try prepare("SELECT id FROM entries WHERE parent_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Int64(parentID))
        var out: [UInt64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(UInt64(sqlite3_column_int64(stmt, 0)))
        }
        return out
    }

    /// 逐行回调，调用方边读边构建。
    public func forEachEntry(_ body: (UInt64, UInt64, String, EntryKind, Int64, Int64, UInt32) -> Void) throws {
        let stmt = try prepare("SELECT id, parent_id, name_key, kind, size, mtime_ns, flags FROM entries ORDER BY id;")
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            body(
                UInt64(sqlite3_column_int64(stmt, 0)),
                UInt64(sqlite3_column_int64(stmt, 1)),
                String(cString: sqlite3_column_text(stmt, 2)),
                EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 3))) ?? .other,
                sqlite3_column_int64(stmt, 4),
                sqlite3_column_int64(stmt, 5) / 1_000_000_000,
                UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 6))
            )
        }
    }

    // MARK: - meta

    public func meta(_ key: String) throws -> String? {
        let stmt = try prepare("SELECT value FROM meta WHERE key = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, key)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return String(cString: sqlite3_column_text(stmt, 0))
    }

    public func setMeta(_ key: String, _ value: String) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, key)
        bind(stmt, 2, value)
        sqlite3_step(stmt)
    }

    public func nextGeneration() throws -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        let current = Int64(try meta("generation") ?? "0") ?? 0
        let next = current + 1
        let stmt = try prepare("INSERT INTO meta (key, value) VALUES ('generation', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, String(next))
        sqlite3_step(stmt)
        return UInt64(next)
    }

    public static let entrySelect = """
    SELECT id, parent_id, name_raw, name_key, kind, size, mtime_ns, ctime_ns, flags, fileid, volume_seq
    FROM entries
    """

    private static func entry(from stmt: OpaquePointer) -> Entry {
        Entry(
            id: UInt64(sqlite3_column_int64(stmt, 0)),
            parentID: UInt64(sqlite3_column_int64(stmt, 1)),
            nameRaw: String(cString: sqlite3_column_text(stmt, 2)),
            kind: EntryKind(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 4))) ?? .other,
            size: sqlite3_column_int64(stmt, 5),
            mtimeNS: sqlite3_column_int64(stmt, 6),
            ctimeNS: sqlite3_column_int64(stmt, 7),
            flags: UInt32(truncatingIfNeeded: sqlite3_column_int64(stmt, 8)),
            fileID: UInt64(bitPattern: sqlite3_column_int64(stmt, 9)),
            volumeSeq: UInt8(truncatingIfNeeded: sqlite3_column_int64(stmt, 10))
        )
    }
}
