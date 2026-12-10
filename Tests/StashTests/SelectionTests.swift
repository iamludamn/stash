import Foundation
import Testing
@testable import Stash

@MainActor
struct SelectionTests {
    @Test func singleAndMultipleSelectionsShareActions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        let middle = try #require(store.appendNote(content: "Middle", sourceApp: nil))
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))

        store.selectNote(first.id)
        #expect(store.selectedNotesInOrder().map(\.id) == [first.id])
        #expect(store.currentActionPaletteItems(targetAppName: "Test").contains { $0.id == "note.edit" })
        store.selectNote(last.id, range: true)
        store.selectNote(middle.id, additive: true)
        #expect(store.selectedNotesInOrder().map(\.id) == [first.id, last.id])

        let actions = store.currentActionPaletteItems(targetAppName: "Test").map(\.id)
        #expect(actions.contains("note.copy"))
        #expect(actions.contains("note.delete"))
        #expect(actions.contains("note.popInsert"))
        #expect(!actions.contains("note.edit"))
        #expect(store.payloadForInsert()?.text == "First\n\nLast")
        #expect(store.document.notes.count == 3)

        store.toggleActionPalette()
        store.closeActionPalette()
        #expect(store.selectedNotesInOrder().map(\.id) == [first.id, last.id])
        #expect(store.moveNotesToShelf([first.id, last.id]))
        #expect(store.document.notes.map(\.id) == [middle.id])
        #expect(store.document.todos.map(\.title) == ["First", "Last"])
        #expect(store.undoLastChange())
        #expect(store.document.notes.map(\.id) == [first.id, middle.id, last.id])
        #expect(store.document.todos.isEmpty)
    }

    @Test func directlyInsertingACardUsesOnlyItsTextAndImage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        let second = try #require(store.appendNote(content: "Second", sourceApp: nil))
        let image = Data([1, 2, 3])
        let clicked = try #require(store.appendScreenshot(pngData: image, caption: "Caption"))
        store.selectNote(first.id, additive: true)
        store.selectNote(second.id, additive: true)

        let payload = try #require(store.payloadForInsert(noteID: clicked.id))
        #expect(payload.text == "Caption")
        #expect(payload.imageData == image)
        #expect(payload.ids == [clicked.id])
        #expect(store.selectedNoteIDs == [first.id, second.id])

        #expect(store.deleteNotes(payload.ids, action: "Inserted"))
        #expect(store.document.notes.map(\.id) == [first.id, second.id])
        #expect(store.undoLastChange())
        #expect(store.payloadForInsert(noteID: clicked.id)?.imageData == image)
    }

    @Test func menuOffersImagesSeparatelyAndKeepsUnsupportedInsertOut() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "Caption", imagePath: "missing.png", sourceApp: nil))
        let next = try #require(store.appendNote(content: "", imagePath: "also-missing.png", sourceApp: nil))
        store.selectNote(first.id)
        #expect(store.payloadForInsert() == nil)
        store.selectNote(next.id, additive: true)
        let actions = store.currentActionPaletteItems(targetAppName: "Test").map(\.id)
        #expect(actions.contains("note.copyImage"))
        #expect(actions.contains("note.copy"))
        #expect(!actions.contains("note.popInsert"))
        #expect(store.document.notes.count == 2)
    }
}
