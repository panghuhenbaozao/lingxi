import Foundation

enum LocalRestoreTransaction {
    private static let journalName = "lingxi_restore_journal.json"
    private struct SavedFile: Codable { let name: String; let original: Data? }
    private struct Journal: Codable { let schemaVersion: Int; let files: [SavedFile] }

    private static func checkedURL(_ name: String, directory: URL) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", name != journalName,
              !name.contains("/"), !name.contains("\\"), !name.contains(":"), !name.contains("\0") else { throw LingxiBackup.BackupError.invalidFormat }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(name).resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().path == root.path else { throw LingxiBackup.BackupError.invalidFormat }
        return url
    }

    static func writeFile(_ name: String, data: Data, directory: URL) throws {
        try data.write(to: checkedURL(name, directory: directory), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    @discardableResult
    static func perform(files: [String: Data], directory: URL, snapshot: ((String) throws -> Data?)? = nil,
                        write: ((String, Data) throws -> Void)? = nil) throws -> Int {
        for name in files.keys { _ = try checkedURL(name, directory: directory) }
        let writer = write ?? { try writeFile($0, data: $1, directory: directory) }
        _ = try recover(directory: directory, write: writer)
        let originals = try files.keys.sorted().map { name -> SavedFile in
            let url = try checkedURL(name, directory: directory)
            let original: Data?
            if let snapshot { original = try snapshot(name) }
            else { original = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil }
            return SavedFile(name: name, original: original)
        }
        let journalURL = directory.appendingPathComponent(journalName)
        let data = try JSONEncoder().encode(Journal(schemaVersion: 1, files: originals))
        try data.write(to: journalURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        do {
            for name in files.keys.sorted() { try writer(name, files[name]!) }
            try FileManager.default.removeItem(at: journalURL)
            return files.count
        } catch {
            // Keep the journal if rollback is interrupted; the next attempt retries it before applying new data.
            do {
                _ = try recover(directory: directory, write: writer)
            } catch {
                Redactor.diagnose("恢复本地快照回滚失败：\(error.localizedDescription)")
            }
            throw error
        }
    }

    @discardableResult
    static func recover(directory: URL, write: ((String, Data) throws -> Void)? = nil) throws -> Bool {
        let journalURL = directory.appendingPathComponent(journalName)
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return false }
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
        guard journal.schemaVersion == 1 else { throw LingxiBackup.BackupError.unsupportedVersion }
        for saved in journal.files { _ = try checkedURL(saved.name, directory: directory) }
        let writer = write ?? { try writeFile($0, data: $1, directory: directory) }
        for saved in journal.files {
            if let original = saved.original { try writer(saved.name, original) }
            else {
                let url = try checkedURL(saved.name, directory: directory)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
        }
        try FileManager.default.removeItem(at: journalURL)
        return true
    }
}
