import Foundation
import SQLite3

enum SQLiteSnapshot {
    enum SnapshotError: LocalizedError {
        case invalid, unavailable, copyFailed
        var errorDescription: String? {
            switch self {
            case .invalid: return "数据库备份无效或缺少必要的数据表，原库未替换。"
            case .unavailable: return "数据库正忙或快照写入失败，请稍后重试。"
            case .copyFailed: return "数据库快照写入或关闭失败，请稍后重试。"
            }
        }
    }

    static func capture(_ database: OpaquePointer) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_snapshot_\(UUID().uuidString).sqlite")
        defer { cleanupSQLiteFiles(at: url) }
        var destination: OpaquePointer?
        guard sqlite3_open_v2(url.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let opened = destination else {
            if let destination { sqlite3_close_v2(destination) }
            throw SnapshotError.unavailable
        }
        var closed = false
        defer {
            if !closed { sqlite3_close_v2(opened) }
        }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        try copy(from: database, to: opened)
        // 源库处于 WAL 模式时，backup 会带入 WAL 头文件标记；切换为 DELETE 日志模式并在读取字节前关闭句柄，
        // 确保导出的单文件快照完全自包含，无需外部 -shm/-wal 即可被只读/读写打开校验。
        guard sqlite3_exec(opened, "PRAGMA journal_mode=DELETE;", nil, nil, nil) == SQLITE_OK else {
            throw SnapshotError.copyFailed
        }
        guard sqlite3_close_v2(opened) == SQLITE_OK else {
            throw SnapshotError.copyFailed
        }
        closed = true
        return try Data(contentsOf: url)
    }

    static func validate(_ data: Data, requiredTables: Set<String>, requiredColumns: [String: Set<String>] = [:]) throws {
        try withSource(data, requiredTables: requiredTables, requiredColumns: requiredColumns) { _ in () }
    }

    static func restore(_ data: Data, to database: OpaquePointer, requiredTables: Set<String>, requiredColumns: [String: Set<String>] = [:]) throws {
        try withSource(data, requiredTables: requiredTables, requiredColumns: requiredColumns) { try copy(from: $0, to: database) }
    }

    private static func cleanupSQLiteFiles(at url: URL) {
        let fm = FileManager.default
        for (label, path) in [
            ("快照", url.path),
            ("WAL", url.path + "-wal"),
            ("SHM", url.path + "-shm"),
            ("journal", url.path + "-journal")
        ] where fm.fileExists(atPath: path) {
            do {
                try fm.removeItem(atPath: path)
            } catch {
                Redactor.diagnose("清理 SQLite \(label) 临时文件失败：\(error.localizedDescription)")
            }
        }
    }

    private static func withSource<T>(_ data: Data, requiredTables: Set<String>, requiredColumns: [String: Set<String>], body: (OpaquePointer) throws -> T) throws -> T {
        guard data.count >= 100, data.count <= 128 * 1024 * 1024,
              data.starts(with: Data("SQLite format 3\0".utf8)) else { throw SnapshotError.invalid }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi_restore_\(UUID().uuidString).sqlite")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        defer { cleanupSQLiteFiles(at: url) }
        var source: OpaquePointer?
        // 对临时副本使用 READWRITE 打开，兼容带有 WAL 头标志的旧快照（READONLY 在无 -shm 伴随文件时会报 SQLITE_CANTOPEN）
        guard sqlite3_open_v2(url.path, &source, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let opened = source else {
            if let source { sqlite3_close_v2(source) }
            throw SnapshotError.invalid
        }
        defer { sqlite3_close_v2(opened) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(opened, "PRAGMA integrity_check;", -1, &statement, nil) == SQLITE_OK, let integrity = statement else { throw SnapshotError.invalid }
        let healthy = sqlite3_step(integrity) == SQLITE_ROW && sqlite3_column_text(integrity, 0).map { String(cString: $0) == "ok" } == true
        sqlite3_finalize(integrity)
        guard healthy else { throw SnapshotError.invalid }
        statement = nil
        guard sqlite3_prepare_v2(opened, "SELECT name FROM sqlite_master WHERE type='table';", -1, &statement, nil) == SQLITE_OK, let tables = statement else { throw SnapshotError.invalid }
        var names = Set<String>()
        while sqlite3_step(tables) == SQLITE_ROW {
            if let name = sqlite3_column_text(tables, 0) { names.insert(String(cString: name)) }
        }
        sqlite3_finalize(tables)
        guard requiredTables.isSubset(of: names) else { throw SnapshotError.invalid }
        for (table, required) in requiredColumns {
            statement = nil
            guard sqlite3_prepare_v2(opened, "SELECT name FROM pragma_table_info(?);", -1, &statement, nil) == SQLITE_OK,
                  let columns = statement else { throw SnapshotError.invalid }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(columns, 1, table, -1, transient)
            var columnNames = Set<String>()
            while sqlite3_step(columns) == SQLITE_ROW {
                if let name = sqlite3_column_text(columns, 0) { columnNames.insert(String(cString: name)) }
            }
            sqlite3_finalize(columns)
            guard required.isSubset(of: columnNames) else { throw SnapshotError.invalid }
        }
        return try body(opened)
    }

    private static func copy(from source: OpaquePointer, to destination: OpaquePointer) throws {
        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else { throw SnapshotError.unavailable }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finish == SQLITE_OK else { throw SnapshotError.unavailable }
    }
}
