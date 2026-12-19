import Foundation
import SQLite3
import XCTest

final class CognitiveMemoryMirrorDeletionTests: XCTestCase {
    func testFailedDeletionRollsBackAndCanBeRetried() throws {
        for table in ["learned_memories", "vault_notes", "vault_links", "autopilot_meta"] {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lingxi-delete-rollback-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let url = directory.appendingPathComponent("memory.sqlite")
            let db = AICognitiveMemoryDB(url: url)
            let memory = CognitiveMemoryFact(
                id: "rollback-id",
                category: "偏好",
                memoryKey: "rollback_test",
                content: "事务回滚测试",
                source: "user_manual"
            )
            let mirrorSlug = "manual-memory-rollback-id"
            let digest = "删除后不应保留在画像里的内容"
            let mocSlug = AICognitiveMemoryDB.normalizeSlug("AI 个人记忆总览")
            db.upsertMemory(memory, isIncognito: false)
            db.setMeta("persona_digest", value: digest)
            db.upsertVaultNote(ObsidianVaultNote(
                slug: mirrorSlug,
                title: memory.content,
                summary: memory.content,
                bodyMarkdown: memory.content,
                source: "user_manual"
            ), extraLinks: [(toTitle: "index-note", relation: "related")], isIncognito: false)
            db.upsertVaultNote(ObsidianVaultNote(
                title: "AI 个人记忆总览",
                folder: .index,
                summary: digest,
                bodyMarkdown: "本机记忆总览\n- 核心画像：\(digest)\n- 其他索引",
                source: "local_auto"
            ), isIncognito: false)
            XCTAssertEqual(db.fetchMemories().count, 1, table)
            XCTAssertTrue(db.promptContextBlock().contains(digest), table)
            XCTAssertNotNil(db.fetchVaultNote(slug: mirrorSlug), table)
            XCTAssertEqual(db.fetchVaultNote(slug: mocSlug)?.summary, digest, table)
            XCTAssertTrue(db.fetchAllVaultLinks().contains { $0.fromSlug == mirrorSlug }, table)

            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
            let opened = try XCTUnwrap(handle)
            defer { sqlite3_close_v2(opened) }
            XCTAssertEqual(sqlite3_exec(opened,
                "CREATE TRIGGER reject_delete BEFORE DELETE ON \(table) BEGIN SELECT RAISE(ABORT, 'controlled failure'); END;",
                nil, nil, nil), SQLITE_OK)

            XCTAssertFalse(db.deleteMemory(id: memory.id), table)
            XCTAssertEqual(db.fetchMemories().first?.id, memory.id, table)
            XCTAssertEqual(db.getMeta("persona_digest"), digest, table)
            XCTAssertTrue(db.promptContextBlock().contains(digest), table)
            XCTAssertNotNil(db.fetchVaultNote(slug: mirrorSlug), table)
            XCTAssertTrue(db.fetchVaultNote(slug: mocSlug)?.bodyMarkdown.contains(digest) == true, table)
            XCTAssertTrue(db.fetchAllVaultLinks().contains { $0.fromSlug == mirrorSlug }, table)

            XCTAssertEqual(sqlite3_exec(opened, "DROP TRIGGER reject_delete;", nil, nil, nil), SQLITE_OK)
            XCTAssertTrue(db.deleteMemory(id: memory.id), table)
            XCTAssertTrue(db.fetchMemories().isEmpty, table)
            XCTAssertNil(db.getMeta("persona_digest"), table)
            XCTAssertFalse(db.promptContextBlock().contains(digest), table)
            XCTAssertNil(db.fetchVaultNote(slug: mirrorSlug), table)
            let scrubbedMOC = try XCTUnwrap(db.fetchVaultNote(slug: mocSlug), table)
            XCTAssertEqual(scrubbedMOC.summary, "本机个人档案索引。", table)
            XCTAssertFalse(scrubbedMOC.bodyMarkdown.contains(digest), table)
            XCTAssertFalse(db.fetchAllVaultLinks().contains { $0.fromSlug == mirrorSlug || $0.toSlug == mirrorSlug }, table)
        }
    }

    func testSuccessfulDeletionBroadcastsCrossProcessCacheInvalidation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-delete-notification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let memory = CognitiveMemoryFact(
            id: "notification-memory-id",
            category: "偏好",
            memoryKey: "notification_memory_test",
            content: "删除通知测试",
            source: "user_manual"
        )
        db.upsertMemory(memory, isIncognito: false)
        let notification = expectation(description: "keyboard process receives memory deletion")
        let observer = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) {
            notification.fulfill()
        }
        defer { withExtendedLifetime(observer) {} }

        XCTAssertTrue(db.deleteMemory(id: memory.id))

        wait(for: [notification], timeout: 1.0)
    }

    func testDeletingMissingMemoryDoesNotClearPersonaDigest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-delete-missing-memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let digest = "仍然有效的用户画像"
        db.setMeta("persona_digest", value: digest)

        _ = db.deleteMemory(id: "missing-memory-id")

        XCTAssertEqual(db.getMeta("persona_digest"), digest)
        XCTAssertTrue(db.promptContextBlock().contains(digest))
    }

    func testDirectVaultNoteDeletionBroadcastsCrossProcessCacheInvalidation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-delete-vault-note-notification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let note = ObsidianVaultNote(
            slug: "direct-delete-notification",
            title: "直接删除通知测试",
            summary: "测试跨进程失效",
            bodyMarkdown: "测试正文",
            source: "user_manual"
        )
        db.upsertVaultNote(note, isIncognito: false)
        let notification = expectation(description: "keyboard process receives vault note deletion")
        let observer = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) {
            notification.fulfill()
        }
        defer { withExtendedLifetime(observer) {} }

        db.deleteVaultNote(slug: note.slug)

        wait(for: [notification], timeout: 1.0)
        XCTAssertNil(db.fetchVaultNote(slug: note.slug))
    }

    func testClearingAllCognitiveDataBroadcastsCrossProcessCacheInvalidation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-clear-memory-notification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        db.upsertMemory(CognitiveMemoryFact(
            id: "clear-all-notification-id",
            category: "偏好",
            memoryKey: "clear_all_notification_test",
            content: "清空通知测试",
            source: "user_manual"
        ), isIncognito: false)
        let notification = expectation(description: "keyboard process receives clear-all invalidation")
        let observer = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) {
            notification.fulfill()
        }
        defer { withExtendedLifetime(observer) {} }

        db.clearAllData()

        wait(for: [notification], timeout: 1.0)
        XCTAssertTrue(db.fetchMemories().isEmpty)
        XCTAssertTrue(db.fetchVaultNotes().isEmpty)
    }

    func testCrossProcessDeletionNotificationInvalidatesCachedPromptContext() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-delete-prompt-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("memory.sqlite")
        let db = AICognitiveMemoryDB(url: url)
        let memory = CognitiveMemoryFact(
            id: "prompt-cache-id",
            category: "隐私",
            memoryKey: "prompt_cache_test",
            content: "不应留在过期提示缓存",
            source: "user_manual"
        )
        db.upsertMemory(memory, isIncognito: false)
        XCTAssertTrue(db.promptContextBlock().contains(memory.content))

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        defer { sqlite3_close_v2(opened) }
        XCTAssertEqual(sqlite3_exec(opened, "DELETE FROM learned_memories WHERE id = 'prompt-cache-id';", nil, nil, nil), SQLITE_OK)

        let invalidated = expectation(description: "delete notification evicts prompt cache")
        let observer = AppGroupNotifications.Observer(name: AppGroupNotifications.cognitiveMemoryChanged) {
            invalidated.fulfill()
        }
        defer { withExtendedLifetime(observer) {} }
        AppGroupNotifications.post(AppGroupNotifications.cognitiveMemoryChanged)
        wait(for: [invalidated], timeout: 1.0)

        XCTAssertFalse(db.promptContextBlock().contains(memory.content))
    }

    func testExternalDeletionInvalidatesCachedPromptWithoutNotification() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-delete-data-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("memory.sqlite")
        let db = AICognitiveMemoryDB(url: url)
        let memory = CognitiveMemoryFact(
            id: "data-version-id",
            category: "隐私",
            memoryKey: "data_version_test",
            content: "未收到通知也不应回放的记忆",
            source: "user_manual"
        )
        db.upsertMemory(memory, isIncognito: false)
        XCTAssertTrue(db.promptContextBlock().contains(memory.content))
        XCTAssertTrue(db.promptContextBlock().contains(memory.content))

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        defer { sqlite3_close_v2(opened) }
        XCTAssertEqual(sqlite3_exec(opened,
            "DELETE FROM learned_memories WHERE id = 'data-version-id';",
            nil, nil, nil), SQLITE_OK)

        XCTAssertFalse(db.promptContextBlock().contains(memory.content))
    }

    func testStaleMemorySnapshotCannotRecreateDeletedMirrorOrLinks() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-stale-memory-mirror-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let memory = CognitiveMemoryFact(
            id: "stale-snapshot-id",
            category: "偏好",
            memoryKey: "stale_snapshot_test",
            content: "删除后不应恢复",
            source: "user_manual"
        )
        let mirror = ObsidianVaultNote(
            slug: AICognitiveMemoryDB.manualMemoryVaultSlug(for: memory.id),
            title: memory.content,
            folder: .persona,
            summary: memory.content,
            bodyMarkdown: "\(memory.content)\n\n相关节点：[[AI 个人记忆总览]]\n#偏好 #手动录入",
            source: "user_manual",
            isPinned: true
        )
        db.upsertMemory(memory, isIncognito: false)
        db.upsertVaultNote(mirror, isIncognito: false, requiredMemoryID: memory.id)
        XCTAssertEqual(db.fetchMemories().first?.id, memory.id)
        XCTAssertNotNil(db.fetchVaultNote(slug: mirror.slug))
        XCTAssertTrue(db.fetchAllVaultLinks().contains { $0.fromSlug == mirror.slug })
        XCTAssertTrue(db.deleteMemory(id: memory.id))

        db.upsertVaultNote(mirror, isIncognito: false, requiredMemoryID: memory.id)

        XCTAssertNil(db.fetchVaultNote(slug: mirror.slug))
        XCTAssertFalse(db.fetchAllVaultLinks().contains { $0.fromSlug == mirror.slug || $0.toSlug == mirror.slug })
    }

    func testDeletingMemoryRemovesLegacyTitleSlugMirrorButKeepsIndependentNote() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-legacy-memory-mirror-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let memory = CognitiveMemoryFact(
            id: "legacy-manual-id",
            category: "偏好",
            memoryKey: "legacy_manual_test",
            content: "喜欢简洁的回答",
            source: "user_manual",
            isPinned: true
        )
        let legacyTitle = String(memory.content.prefix(12))
        let legacySlug = "喜欢简洁的回答"
        db.upsertMemory(memory, isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(
            title: legacyTitle,
            folder: .persona,
            summary: "经过手动编辑的旧摘要",
            bodyMarkdown: "\(memory.content)\n\n相关节点：[[AI 个人记忆总览]]\n#偏好 #手动录入",
            source: "user_manual",
            isPinned: true
        ), isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(
            slug: "independent-legacy-title-note",
            title: legacyTitle,
            folder: .persona,
            summary: "独立笔记内容",
            bodyMarkdown: "不属于认知记忆的独立内容",
            source: "user_manual",
            isPinned: true
        ), isIncognito: false)

        XCTAssertTrue(db.deleteMemory(id: memory.id))

        XCTAssertNil(db.fetchVaultNote(slug: legacySlug))
        XCTAssertEqual(db.fetchVaultNote(slug: "independent-legacy-title-note")?.summary, "独立笔记内容")
    }

    func testDeletingMemoryRemovesOnlyItsVaultMirror() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-memory-mirror-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("memory.sqlite"))
        let memory = CognitiveMemoryFact(
            id: "manual-id-123",
            category: "偏好",
            memoryKey: "manual_test",
            content: "喜欢简洁的回答",
            source: "user_manual",
            isPinned: true
        )
        let mirrorSlug = "manual-memory-manual-id-123"
        db.upsertMemory(memory, isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(
            slug: mirrorSlug,
            title: "喜欢简洁的回答",
            folder: .persona,
            summary: memory.content,
            bodyMarkdown: "\(memory.content)\n\n[[独立笔记]]",
            source: "user_manual",
            isPinned: true
        ), extraLinks: [(toTitle: "independent-note", relation: "related")], isIncognito: false)
        db.upsertVaultNote(ObsidianVaultNote(
            slug: "independent-note",
            title: "喜欢简洁的回答",
            folder: .persona,
            summary: "独立撰写，标题相同",
            bodyMarkdown: "不属于认知记忆的独立内容\n\n[[\(mirrorSlug)]]",
            source: "user_manual",
            isPinned: true
        ), isIncognito: false)

        XCTAssertTrue(db.deleteMemory(id: memory.id))

        XCTAssertTrue(db.fetchMemories().isEmpty)
        XCTAssertNil(db.fetchVaultNote(slug: mirrorSlug))
        XCTAssertEqual(db.fetchVaultNote(slug: "independent-note")?.summary, "独立撰写，标题相同")
        XCTAssertFalse(db.fetchAllVaultLinks().contains { $0.fromSlug == mirrorSlug || $0.toSlug == mirrorSlug })
    }
}
