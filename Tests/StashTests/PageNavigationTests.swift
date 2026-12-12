import Foundation
import Testing
@testable import Stash

@MainActor
struct PageNavigationTests {
    @Test func clipsAndTasksDescribeTheSameDestinationsAcrossActionsAndFeedback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        func title(_ id: String) -> String? {
            store.currentActionPaletteItems(targetAppName: nil).first { $0.id == id }?.title
        }

        let clip = try #require(store.appendNote(content: "Test the shortcuts", sourceApp: nil))
        #expect(store.panelPage.title == "Clips")
        #expect(title("panel.toggleTodo") == "Open Tasks")
        store.selectNote(clip.id)
        #expect(title("note.moveToTodo") == "Move to Tasks")
        #expect(store.moveNotesToShelf([clip.id]))
        #expect(store.statusBanner == "Moved to Tasks · ⌘Z")

        store.showPage(.shelf)
        #expect(store.panelPage.title == "Tasks")
        #expect(title("panel.toggleTodo") == "Open Clips")
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(title("todo.moveToStash") == "Move to Clips")
        let taskID = try #require(store.keyboardFocusedTodoID)
        #expect(store.moveTodoToStash(taskID))
        #expect(store.statusBanner == "Moved to Clips · ⌘Z")
        #expect(store.document.notes.map(\.content) == [clip.content])
        #expect(store.document.todos.isEmpty)
    }

    @Test func shelfNavigationStaysOnShelfAndPreservesDrafts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let note = try #require(store.appendNote(content: "Stash item", sourceApp: nil))
        let shelfItem = try #require(store.addTodo(title: "Shelf item"))
        store.composerText = "Stash draft"
        store.todoComposerText = "Shelf draft"

        #expect(store.moveKeyboardFocus(up: true, fromComposer: true))
        #expect(store.keyboardFocusedNoteID == note.id)

        store.showPage(.shelf)
        #expect(store.isPageHeaderFocused)
        #expect(store.keyboardFocusedNoteID == nil)
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.keyboardFocusedTodoID == shelfItem.id)
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false))
        #expect(!store.isPageHeaderFocused)
        #expect(store.keyboardFocusedTodoID == shelfItem.id)
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.keyboardFocusedTodoID == nil)
        #expect(store.todoFocusRequestID == 1)
        #expect(store.composerFocusRequestID == 0)

        store.prepareForPanelOpening()
        #expect(store.panelPage == .stash)
        #expect(!store.hasAnyKeyboardFocus)
        #expect(store.selectedNoteIDs.isEmpty)
        #expect(store.composerFocusRequestID == 1)
        #expect(store.composerText == "Stash draft")
        #expect(store.todoComposerText == "Shelf draft")
    }

    @Test func navigationFromComposerTargetsTheSelectedCardForInsert() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))
        store.selectNote(first.id)
        store.prepareForPanelOpening()
        #expect(!store.hasAnyKeyboardFocus)
        #expect(store.selectedNoteIDs.isEmpty)
        #expect(store.stashScrollToEndRequestID == 1)
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: true))
        #expect(store.selectedNoteIDs.isEmpty)
        #expect(store.moveKeyboardFocus(up: true, fromComposer: true))
        #expect(store.selectedNoteIDs == [last.id])
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.selectedNoteIDs.isEmpty)
        #expect(!store.hasAnyKeyboardFocus)
        #expect(store.composerFocusRequestID == 2)
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: true))
        #expect(store.composerFocusRequestID == 2)
        #expect(store.moveKeyboardFocus(up: true, fromComposer: true))
        #expect(store.selectedNoteIDs == [last.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false))
        #expect(store.selectedNoteIDs == [first.id])
        let focusedID = try #require(store.keyboardFocusedNoteID)
        #expect(store.payloadForInsert(noteID: focusedID)?.ids == [first.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false))
        #expect(store.selectedNoteIDs == [first.id])
        #expect(!store.isPageHeaderFocused)
        store.prepareForPanelOpening()
        #expect(store.stashScrollToEndRequestID == 2)
    }

    @Test func swipeSwitchesOnceAndIgnoresVerticalGestures() {
        var swipe = HorizontalPageSwipe()
        #expect(swipe.update(phase: .began, x: -15, y: 1) == nil)
        #expect(swipe.update(phase: .changed, x: -30, y: 1) == true)
        #expect(swipe.update(phase: .changed, x: -60, y: 0) == nil)
        #expect(swipe.update(phase: .ended, x: 0, y: 0) == nil)
        #expect(swipe.update(phase: .began, x: 5, y: 24) == nil)
        #expect(swipe.update(phase: .changed, x: 60, y: 0) == nil)
        #expect(swipe.update(phase: .began, x: 50, y: 0) == false)
    }
}
