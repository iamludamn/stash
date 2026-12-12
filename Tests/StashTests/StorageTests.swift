import Foundation
import Testing
@testable import Stash

@MainActor
struct StorageTests {
    @Test func rebrandKeepsLegacyFilesAndUserText() throws {
        let directory = try makeStorageDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let note = StashNote(content: "Read the Stash docs")
        var legacy = StashDocument()
        legacy.notes = [note]
        let json = directory.appendingPathComponent("stash.json")
        try JSONEncoder().encode(legacy).write(to: json)

        let store = StashStore(storageDirectory: directory)
        #expect(store.document.notes == [note])
        let todo = try #require(store.addTodo(title: "Upgrade to Eaty"))
        let exported = try String(contentsOf: directory.appendingPathComponent("stash.md"), encoding: .utf8)
        #expect(exported.contains("## Tasks\n- [ ] Upgrade to Eaty"))
        #expect(exported.contains("## Clips\n- [ ] Read the Stash docs"))
        let saved = try JSONDecoder().decode(StashDocument.self, from: Data(contentsOf: json))
        #expect(saved.todos == [todo])
        #expect(StashStore(storageDirectory: directory).document.notes == [note])
    }

    @Test func legacySectionsDecodeAsNotes() throws {
        let noteJSON = """
        {"sections":[{"notes":[{"id":"77DEAA0A-939D-4F5E-8BC8-6B0D2B1C924A","content":"Legacy note","isDone":false,"createdAt":0,"updatedAt":0}]}]}
        """
        let document = try JSONDecoder().decode(StashDocument.self, from: Data(noteJSON.utf8))
        #expect(document.notes.map(\.content) == ["Legacy note"])
        #expect(document.todos.isEmpty)
    }

    @Test func undoRestoresDeletedScreenshotAndKeepsLaterCapture() throws {
        let directory = try makeStorageDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aovcAAAAASUVORK5CYII="
        ))
        let screenshot = try #require(store.appendScreenshot(pngData: png, caption: "Captured context"))

        #expect(store.deleteNotes([screenshot.id]))
        let laterNote = try #require(store.appendNote(content: "Later capture", sourceApp: nil))
        #expect(store.undoLastChange())
        #expect(store.document.notes.map(\.id) == [screenshot.id, laterNote.id])
        #expect(store.imageData(for: screenshot) == png)

        let reloaded = StashStore(storageDirectory: directory)
        #expect(reloaded.document == store.document)
        #expect(reloaded.imageData(for: screenshot) == png)
    }

    @Test func corruptStorePreservesOriginalFile() throws {
        let directory = try makeStorageDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = directory.appendingPathComponent("stash.json")
        let original = Data("unreadable JSON".utf8)
        try original.write(to: json)

        let store = StashStore(storageDirectory: directory)
        #expect(store.isStorageCorrupted)
        #expect(store.appendNote(content: "Keep this draft", sourceApp: nil) == nil)
        #expect(try Data(contentsOf: json) == original)
    }

    private func makeStorageDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
