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
