import Foundation
import NFSKit
import SQLite3

struct Node: Sendable {
    static let root: Int64 = 1
    let id: Int64, parent: Int64
    let entry: NFSEntry
}

/// Gives every file a lasting identifier. NFS only has paths, which change when a folder is renamed; here a file is
/// a number, with its parent and name beside it. Also remembers what disappeared, to tell the Files app.
final class NodeStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(url: URL) throws {
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        sqlite3_busy_timeout(db, 3000) // an extension instance on its way out may still be writing
        try run("PRAGMA journal_mode=WAL")
        try run("CREATE TABLE IF NOT EXISTS node (id INTEGER PRIMARY KEY AUTOINCREMENT, parent INTEGER, name TEXT, dir INTEGER, size INTEGER, modified REAL, gone REAL, listed INTEGER DEFAULT 0, UNIQUE(parent, name))")
        try run("INSERT OR IGNORE INTO node (id, parent, name, dir, size, modified) VALUES (1, 0, '', 1, 0, 0)")
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    private func run(_ sql: String, _ values: [Any] = []) throws -> [[Any]] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        func failure() -> Error { CocoaError(.fileWriteUnknown, userInfo: [NSDebugDescriptionErrorKey: String(cString: sqlite3_errmsg(db))]) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        for (i, value) in values.enumerated() {
            let at = Int32(i + 1)
            switch value {
            case let v as Int64: sqlite3_bind_int64(statement, at, v)
            case let v as Double: sqlite3_bind_double(statement, at, v)
            case let v as String: sqlite3_bind_text(statement, at, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            default: preconditionFailure("unsupported value")
            }
        }
        var rows: [[Any]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { i -> Any in
                    switch sqlite3_column_type(statement, i) {
                    case SQLITE_INTEGER: sqlite3_column_int64(statement, i)
                    case SQLITE_FLOAT: sqlite3_column_double(statement, i)
                    case SQLITE_TEXT: String(cString: sqlite3_column_text(statement, i))
                    default: NSNull()
                    }
                })
            default: throw failure()
            }
        }
    }

    private static let columns = "id, parent, name, dir, size, modified"
    private func node(_ row: [Any]) -> Node {
        Node(id: row[0] as! Int64, parent: row[1] as! Int64, entry: NFSEntry(
            name: row[2] as! String, isDirectory: row[3] as! Int64 == 1, size: row[4] as! Int64,
            modified: Date(timeIntervalSince1970: row[5] as? Double ?? 0)))
    }

    func node(_ id: Int64) throws -> Node? {
        try run("SELECT \(Self.columns) FROM node WHERE id = ? AND gone IS NULL", [id]).first.map(node)
    }

    func path(_ id: Int64) throws -> String? {
        var names: [String] = [], at = id
        while at != Node.root {
            guard let n = try node(at), names.count < 512 else { return nil }
            names.append(n.entry.name)
            at = n.parent
        }
        return "/" + names.reversed().joined(separator: "/")
    }

    func upsert(_ entry: NFSEntry, in parent: Int64) throws -> Node {
        let dir: Int64 = entry.isDirectory ? 1 : 0
        // A file that became a folder is something else entirely.
        try forget("parent = ? AND name = ? AND dir <> ?", [parent, entry.name, dir])
        return node(try run("""
            INSERT INTO node (parent, name, dir, size, modified) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(parent, name) DO UPDATE SET size = excluded.size, modified = excluded.modified, gone = NULL RETURNING \(Self.columns)
            """, [parent, entry.name, dir, entry.size, entry.modified.timeIntervalSince1970])[0])
    }

    /// Records a whole folder listing; whatever it no longer holds is marked as gone.
    func replaceChildren(of parent: Int64, with entries: [NFSEntry]) throws -> [Node] {
        lock.lock() // the whole transaction: another thread's BEGIN inside it would fail
        defer { lock.unlock() }
        try run("BEGIN")
        do {
            let before = try run("SELECT id, name FROM node WHERE parent = ? AND gone IS NULL", [parent])
            let names = Set(entries.map(\.name))
            let nodes = try entries.map { try upsert($0, in: parent) }
            for row in before where !names.contains(row[1] as! String) { try markGone(row[0] as! Int64) }
            try run("UPDATE node SET listed = 1 WHERE id = ?", [parent])
            try run("COMMIT")
            return nodes
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    /// With everything inside it. The root never goes: without it nothing could be found again.
    func markGone(_ id: Int64) throws {
        try run("""
            WITH RECURSIVE tree(id) AS (VALUES (?) UNION SELECT node.id FROM node JOIN tree ON node.parent = tree.id)
            UPDATE node SET gone = ? WHERE id IN (SELECT id FROM tree) AND id <> 1 AND gone IS NULL
            """, [id, Date().timeIntervalSince1970])
    }

    /// Marks as gone what matches, and frees its name for something else: no file has a "/" in it. The row stays, to tell the Files app.
    private func forget(_ condition: String, _ values: [Any]) throws {
        for row in try run("SELECT id FROM node WHERE \(condition)", values) {
            try markGone(row[0] as! Int64)
            try run("UPDATE node SET name = id || '/' || name WHERE id = ?", [row[0]])
        }
    }

    func move(_ id: Int64, to parent: Int64, name: String) throws {
        try forget("parent = ? AND name = ? AND id <> ?", [parent, name, id])
        try run("UPDATE node SET parent = ?, name = ? WHERE id = ?", [parent, name, id])
    }

    func gone(since date: Double, in parent: Int64?) throws -> [Int64] {
        let rows = try parent.map { try run("SELECT id FROM node WHERE gone >= ? AND parent = ?", [date, $0]) } ?? run("SELECT id FROM node WHERE gone >= ?", [date])
        return rows.map { $0[0] as! Int64 }
    }

    /// Folders someone has looked into: the only ones worth checking for changes.
    func listedFolders() throws -> [Int64] {
        try run("SELECT id FROM node WHERE listed = 1 AND gone IS NULL ORDER BY id LIMIT 64").map { $0[0] as! Int64 }
    }
}
