import Foundation
import Testing
@testable import Stash

@MainActor
struct ListShortcutTests {
    private func withStore(_ test: (StashStore, [UUID]) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let ids = try ["First", "Second", "Third", "Last"].map { text in
            try #require(store.appendNote(content: text, sourceApp: nil)).id
        }
        try test(store, ids)
    }

    @Test func selectAllAndPreviewSkipHiddenCardsAndKeepFocus() throws {
        try withStore { store, ids in
            store.toggleDone(ids: [ids[1]])
            store.selectNote(ids[2])
            store.selectAllVisibleNotes()
            let visible = [ids[0], ids[2], ids[3]]
            #expect(store.selectedNotesInOrder().map(\.id) == visible)
            #expect(store.keyboardFocusedNoteID == ids[2])
            store.showPreview(ids[2])
            store.stepPreview(up: true)
            #expect(store.previewNoteID == ids[0])
            store.stepPreview(up: true)
            #expect(store.previewNoteID == ids[0])
            for _ in 0..<3 { store.stepPreview(up: false) }
            #expect(store.previewNoteID == ids[3])
            store.closePreview()
            #expect(store.keyboardFocusedNoteID == ids[2])
            #expect(store.selectedNotesInOrder().map(\.id) == visible)
            #expect(store.hasExtendedSelection)
            store.clearChecks()
            #expect(!store.hasExtendedSelection)
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == ids[2])
        }
    }

    @Test func deleteMovesToNextThenPreviousAndSupportsOneUndoPerBatch() throws {
        try withStore { store, ids in
            store.selectNote(ids[3])
            store.selectNote(ids[1], additive: true)
            #expect(store.deleteListSelection())
            #expect(store.orderedVisibleNoteIDs == [ids[0], ids[2]])
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == ids[2])
            #expect(store.deleteListSelection())
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == ids[0])
            #expect(store.undoLastChange())
            #expect(store.orderedVisibleNoteIDs == [ids[0], ids[2]])
            #expect(store.undoLastChange())
            #expect(store.orderedVisibleNoteIDs == ids)
        }
    }

    @Test func deletingAllVisibleCardsLeavesHiddenOnesAlone() throws {
        try withStore { store, ids in
            store.toggleDone(ids: [ids[2]])
            store.selectAllVisibleNotes()
            #expect(store.deleteListSelection())
            #expect(store.document.notes.map(\.id) == [ids[2]])
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == nil)
            #expect(!store.deleteListSelection())
            #expect(store.undoLastChange())
            #expect(store.document.notes.map(\.id) == ids)
        }
    }

    @Test func deleteDoesNotRemoveSkippedFocusOrAdvanceAfterSaveFailure() throws {
        try withStore { store, ids in
            store.selectNote(ids[0])
            store.selectNote(ids[1], additive: true)
            store.toggleFocusedNoteSelection()
            #expect(store.keyboardFocusedNoteID == ids[1])
            #expect(store.selectedNoteIDs == [ids[0]])
            #expect(store.deleteListSelection())
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == ids[1])
            let other = StashStore(storageDirectory: store.storageDirectory)
            #expect(other.appendNote(content: "Newer change", sourceApp: nil) != nil)
            #expect(!store.deleteListSelection())
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.keyboardFocusedNoteID == ids[1])
            #expect(store.orderedVisibleNoteIDs == Array(ids.dropFirst()))
        }
    }

    @Test func shelfDeletionLeavesStashUntouched() throws {
        try withStore { store, ids in
            let first = try #require(store.addTodo(title: "A"))
            let second = try #require(store.addTodo(title: "B"))
            store.showPage(.shelf)
            store.selectAllVisibleNotes()
            #expect(store.selectedNoteIDs.isEmpty)
            #expect(store.moveKeyboardFocus(up: false, fromComposer: false))
            #expect(store.keyboardFocusedTodoID == first.id)
            #expect(store.deleteListSelection())
            #expect(store.keyboardFocusedTodoID == second.id)
            #expect(store.orderedVisibleNoteIDs == ids)
            #expect(store.undoLastChange())
            #expect(store.visibleTodos == [first, second])
        }
    }
}
