import Foundation
import Testing
@testable import Stash

@MainActor
struct PageNavigationTests {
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
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.todoFocusRequestID == 1)
        #expect(store.composerFocusRequestID == 0)

        store.prepareForPanelOpening()
        #expect(store.panelPage == .stash)
        #expect(store.keyboardFocusedNoteID == note.id)
        #expect(store.selectedNoteIDs == [note.id])
        #expect(store.composerFocusRequestID == 0)
        #expect(store.composerText == "Stash draft")
        #expect(store.todoComposerText == "Shelf draft")
    }

    @Test func panelOpeningSelectsFirstVisibleCardOrFocusesTabs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        store.prepareForPanelOpening()
        #expect(store.isPageHeaderFocused)
        #expect(store.composerFocusRequestID == 0)

        let hidden = try #require(store.appendNote(content: "Completed", sourceApp: nil))
        let first = try #require(store.appendNote(content: "First visible", sourceApp: nil))
        let second = try #require(store.appendNote(content: "Second visible", sourceApp: nil))
        store.toggleDone(ids: [hidden.id])
        store.selectNote(second.id)
        store.prepareForPanelOpening()
        #expect(store.selectedNoteIDs == [first.id])
        #expect(store.keyboardFocusedNoteID == first.id)
        #expect(!store.isPageHeaderFocused)
        #expect(store.composerFocusRequestID == 0)
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.selectedNoteIDs == [second.id])
        #expect(!store.moveKeyboardFocus(up: false, fromComposer: false))
        #expect(store.composerFocusRequestID == 1)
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
