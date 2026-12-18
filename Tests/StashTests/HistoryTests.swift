import Foundation
import SQLite3
import Testing
@testable import Stash

@MainActor
struct HistoryTests {
    @Test func recentCardsKeepOnlyTheLatestRemovalOfEachOfTwentyCards() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        for index in 0...20 {
            let note = try #require(store.appendNote(content: String(index), sourceApp: nil))
            #expect(store.deleteNotes([note.id]))
        }
        store.showRecentlyRemoved()
        #expect(store.removedNotes?.map(\.content) == (1...20).reversed().map { String($0) })
        let card = try #require(store.removedNotes?.last)
        #expect(store.restoreRemovedNote(card.id))
        store.updateNote(id: card.id, content: "Updated")
        #expect(store.deleteNotes([card.id], action: "Inserted"))
        store.showRecentlyRemoved()
        #expect(store.removedNotes?.first?.content == "Updated")
        #expect(store.removedNotes?.filter { $0.id == card.id }.count == 1)
    }

    @Test func restoreAfterRestartPreservesAttachmentsAndCanBeUndone() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = StashStore(storageDirectory: directory)
        let bytes = Data([1, 2, 3])
        let shot = try #require(first.appendScreenshot(pngData: bytes, caption: "Shot"))
        let deleted = try #require(first.appendNote(content: "Deleted", sourceApp: nil))
        #expect(first.deleteNotes([deleted.id]))
        #expect(first.deleteNotes([shot.id], action: "Inserted"))

        let store = StashStore(storageDirectory: directory)
        store.showRecentlyRemoved()
        #expect(store.removedNotes?.map(\.id) == [shot.id, deleted.id])
        #expect(store.restoreRemovedNote(shot.id))
        #expect(!store.isActionPaletteOpen)
        #expect(store.keyboardFocusedNoteID == shot.id)
        #expect(!store.restoreRemovedNote(shot.id))
        let reopened = StashStore(storageDirectory: directory)
        let restored = try #require(reopened.note(for: shot.id))
        #expect(reopened.imageData(for: restored) == bytes)
        #expect(restored.content == "Shot")
        reopened.showRecentlyRemoved()
        #expect(reopened.removedNotes?.map(\.id) == [deleted.id])
        #expect(store.undoLastChange())
        store.showRecentlyRemoved()
        #expect(store.removedNotes?.map(\.id) == [shot.id, deleted.id])
    }

    @Test func recentCardsExcludeMovesMergesAndUndoneDeletes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let a = try #require(store.appendNote(content: "A", sourceApp: nil))
        let b = try #require(store.appendNote(content: "B", sourceApp: nil))
        #expect(store.deleteNotes([b.id]))
        #expect(store.undoLastChange())
        store.selectNote(a.id)
        store.selectNote(b.id, additive: true)
        store.mergeNotes()
        #expect(store.moveNotesToShelf([a.id]))
        let todo = try #require(store.visibleTodos.first)
        #expect(store.moveTodoToStash(todo.id))
        #expect(store.undoLastChange())
        store.showRecentlyRemoved()
        #expect(store.removedNotes == [])
    }

    @Test func restoreDoesNotCreateBrokenCardsOrOverwriteNewerChanges() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let missing = try #require(store.appendNote(content: "", imagePath: "missing.png", sourceApp: nil))
        let note = try #require(store.appendNote(content: "Text", sourceApp: nil))
        #expect(store.deleteNotes([missing.id, note.id]))
        store.showRecentlyRemoved()
        #expect(!store.restoreRemovedNote(missing.id))
        store.showRecentlyRemoved()
        let other = StashStore(storageDirectory: directory)
        #expect(other.appendNote(content: "Later", sourceApp: nil) != nil)
        #expect(!store.restoreRemovedNote(note.id))
        #expect(store.document.notes.isEmpty)
        #expect(StashStore(storageDirectory: directory).document == other.document)
    }

    @Test func recordsLegacyBaselineAndChangesWithoutLosingScreenshots() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = StashNote(content: "Before edit")
        let legacy = StashDocument(notes: [original])
        let jsonURL = directory.appendingPathComponent("stash.json")
        try JSONEncoder().encode(legacy).write(to: jsonURL)
        let store = StashStore(storageDirectory: directory)
        #expect(store.document == legacy)

        store.updateNote(id: original.id, content: "After edit")
        store.selectNote(original.id)
        store.toggleActionPalette()
        let screenshot = try #require(store.appendScreenshot(pngData: Data([1, 2, 3]), caption: "Screenshot"))
        #expect(store.replaceScreenshot(noteID: screenshot.id, pngData: Data([4, 5, 6]), caption: "Annotated"))
        let replacement = try #require(store.note(for: screenshot.id))
        #expect(store.deleteNotes([original.id, screenshot.id]))
        #expect(store.undoLastChange())

        let reloaded = StashStore(storageDirectory: directory)
        #expect(reloaded.document == store.document)
        #expect(reloaded.imageData(for: screenshot) == Data([1, 2, 3]))
        #expect(reloaded.imageData(for: replacement) == Data([4, 5, 6]))
        #expect(try JSONDecoder().decode(StashDocument.self, from: Data(contentsOf: jsonURL)) == store.document)

        try withDatabase(in: directory) { db in
            let actions = try values(db, "SELECT action FROM change_events ORDER BY id")
            let edit = try values(db, """
                SELECT json_extract(before_json, '$.content') || ' → ' || json_extract(after_json, '$.content')
                FROM item_changes WHERE event_id = 2
                """)
            let deletedCount = try values(db, "SELECT count(*) FROM item_changes WHERE event_id = 5 AND after_json IS NULL")
            #expect(actions == ["Imported baseline", "Edited note", "Captured screenshot", "Updated screenshot", "Deleted", "Undo"])
            #expect(edit == ["Before edit → After edit"])
            #expect(deletedCount == ["2"])
        }
    }

    @Test func replacedSnapshotWithSameRevisionCannotBeOverwritten() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        try #require(store.appendNote(content: "Original", sourceApp: nil) != nil)
        try withDatabase(in: directory) { db in
            let sql = "UPDATE current_state SET document_json = replace(document_json, 'Original', 'External')"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        #expect(store.appendNote(content: "Stale", sourceApp: nil) == nil)
        #expect(StashStore(storageDirectory: directory).document.notes.first?.content == "External")
    }

    @Test func failedOrStaleWritesDoNotCommitDocumentOrHistory() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = StashStore(storageDirectory: directory)
        let stale = StashStore(storageDirectory: directory)
        let note = try #require(first.appendNote(content: "Keep", sourceApp: nil))
        #expect(stale.appendNote(content: "Stale write", sourceApp: nil) == nil)

        try withDatabase(in: directory) { db in
            let sql = """
                CREATE TRIGGER reject_snapshot BEFORE UPDATE ON current_state
                BEGIN SELECT RAISE(ABORT, 'test transaction rollback'); END;
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        #expect(!first.deleteNotes([note.id]))
        #expect(first.note(for: note.id) == note)
        #expect(StashStore(storageDirectory: directory).note(for: note.id) == note)
        try withDatabase(in: directory) { db in
            let actions = try values(db, "SELECT action FROM change_events ORDER BY id")
            let changeCount = try values(db, "SELECT count(*) FROM item_changes")
            #expect(actions == ["Added to Eaty"])
            #expect(changeCount == ["1"])
        }
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func withDatabase(in directory: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open_v2(directory.appendingPathComponent("history.sqlite3").path,
                                    &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        try body(try #require(db))
    }

    private func values(_ db: OpaquePointer, _ sql: String) throws -> [String] {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        try #require(sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK)
        var result: [String] = []
        var code = sqlite3_step(query)
        while code == SQLITE_ROW {
            result.append(String(cString: try #require(sqlite3_column_text(query, 0))))
            code = sqlite3_step(query)
        }
        try #require(code == SQLITE_DONE)
        return result
    }
}
