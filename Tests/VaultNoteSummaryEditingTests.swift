import Foundation
import XCTest

final class VaultNoteSummaryEditingTests: XCTestCase {
    func testExplicitSummaryReplacementCanClearWithoutChangingDefaultUpsertBehavior() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-vault-summary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let db = AICognitiveMemoryDB(url: directory.appendingPathComponent("vault.sqlite"))
        db.upsertVaultNote(ObsidianVaultNote(
            title: "可编辑笔记",
            summary: "原有摘要",
            bodyMarkdown: "原有正文",
            source: "user_manual"
        ), isIncognito: false)

        db.upsertVaultNote(ObsidianVaultNote(
            title: "可编辑笔记",
            summary: "",
            bodyMarkdown: "自动同步更新的正文",
            source: "ai_llm"
        ), isIncognito: false)
        XCTAssertEqual(db.fetchVaultNote(slug: "可编辑笔记")?.summary, "原有摘要")

        db.upsertVaultNote(ObsidianVaultNote(
            title: "可编辑笔记",
            summary: "",
            bodyMarkdown: "手动编辑后的正文",
            source: "user_manual"
        ), isIncognito: false, replaceSummary: true)
        let saved = try XCTUnwrap(db.fetchVaultNote(slug: "可编辑笔记"))
        XCTAssertEqual(saved.summary, "")
        XCTAssertEqual(saved.bodyMarkdown, "手动编辑后的正文")
    }
}
