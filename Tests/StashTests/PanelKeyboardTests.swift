import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Stash

/// Send real key events to the panel's local handler without posting system
/// events, showing a window, activating an app or writing the general clipboard.
@MainActor
struct PanelKeyboardTests {
    @MainActor private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: StashStore
        let app = StashAppDelegate()
        let controller = FloatingPanelController(rootView: EmptyView())
        let composer = SubmittingTextView()
        let editor = NSTextView()
        var inserted: StashStore.InsertPayload?

        init() throws {
            store = StashStore(storageDirectory: directory)
            app.connectPanel(controller, store: store) { [weak self] in
                self?.inserted = self?.store.payloadForReturn()
            }
            controller.panel.contentView?.addSubview(composer)
            controller.panel.contentView?.addSubview(editor)
            store.prepareForPanelOpening()
            try #require(controller.panel.makeFirstResponder(composer))
        }

        func close() {
            controller.stop()
            try? FileManager.default.removeItem(at: directory)
        }

        @discardableResult
        func send(_ code: Int, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> Bool {
            PanelKeyboardTests.send(code, flags, repeatKey: repeatKey, to: controller)
        }

        func edit() -> Bool { send(kVK_ANSI_E, .command) }
    }

    private static func send(_ code: Int, _ flags: NSEvent.ModifierFlags = [],
                             repeatKey: Bool = false, to controller: FloatingPanelController) -> Bool {
        let text = [kVK_ANSI_E: "e", kVK_ANSI_K: "k", kVK_Return: "\r", kVK_Space: " "][code] ?? ""
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 1, windowNumber: controller.panel.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: UInt16(code))!
        return controller.onKeyEvent?(event) == true
    }

    @Test(.serialized, arguments: [PanelPage.stash, .shelf])
    func mountedPanelKeepsFocusInTheRequestedEditor(page: PanelPage) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = StashStore(storageDirectory: directory)
        let app = StashAppDelegate()
        store.appendNote(content: "Original", sourceApp: nil)
        store.addTodo(title: "Original")
        let root = ContentView(store: store, hotkeys: GlobalHotkeyManager(), onRequestTypingFocus: {},
                               onRequestPanelFocus: {}, onInsertNote: { _ in }, onReviewRecording: { _ in }, onReturn: {},
                               onExecuteActionItem: { _ in })
        let controller = FloatingPanelController(rootView: root)
        defer {
            controller.stop()
            withExtendedLifetime(app) {}
            try? FileManager.default.removeItem(at: directory)
        }
        app.connectPanel(controller, store: store, onReturn: {})
        let panel = controller.panel
        let view = try #require(panel.contentView)
        func flush() async throws {
            // Let SwiftUI mount the field editor and drain pending responder changes.
            for _ in 0..<4 {
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(!panel.isVisible)
        }
        try await flush()
        store.showPage(page, focusComposer: true)
        try await flush()
        let composer = try #require(panel.firstResponder as? SubmittingTextView)
        composer.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        let selection = NSRange(location: 1, length: 1)
        composer.setSelectedRange(selection)
        try #require(Self.send(kVK_ANSI_K, .command, to: controller))
        try await flush()
        try #require(Self.send(kVK_Escape, to: controller))
        try await flush()
        #expect(panel.firstResponder === composer)
        #expect(composer.string == "草稿")
        #expect(composer.selectedRange() == selection)
        composer.insertText("", replacementRange: NSRange(location: 0, length: 2))
        try await flush()
        try #require(Self.send(kVK_UpArrow, to: controller))
        try await flush()
        // No run loop turn between leaving the last row and starting the edit.
        try #require(Self.send(kVK_DownArrow, to: controller))
        try #require(Self.send(kVK_ANSI_E, .command, to: controller))
        try await flush()
        let editor = try #require(panel.firstResponder as? NSTextView)
        try #require(!(editor is SubmittingTextView))
        editor.insertText("改写", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await flush()
        #expect(store.inlineEditDraft == "改写")
        #expect(composer.string.isEmpty)
        try #require(Self.send(kVK_Return, to: controller))
        try await flush()
        #expect(!store.isEditing)
        let disk = StashStore(storageDirectory: directory)
        #expect(disk.visibleNotes.first?.content == (page == .stash ? "改写" : "Original"))
        #expect(disk.visibleTodos.first?.title == (page == .shelf ? "改写" : "Original"))
    }

    @Test func arrowsKeepChecksAndReturnUsesOnlyChecks() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let ids = try ["A", "B", "C", "D"].map { try #require(s.appendNote(content: $0, sourceApp: nil)).id }
        f.send(kVK_UpArrow)
        #expect(s.selectedNoteIDs.isEmpty)
        #expect(s.keyboardFocusedNoteID == ids[3])
        f.send(kVK_Return)
        #expect(f.inserted?.ids == [ids[3]])
        f.send(kVK_Return, .command)
        f.send(kVK_Return, .command, repeatKey: true)
        f.send(kVK_UpArrow)
        #expect(s.selectedNoteIDs == [ids[3]])
        #expect(s.keyboardFocusedNoteID == ids[2])
        f.send(kVK_Return)
        #expect(f.inserted?.ids == [ids[3]])
        f.send(kVK_UpArrow)
        f.send(kVK_ANSI_KeypadEnter, .command)
        f.send(kVK_DownArrow)
        #expect(s.keyboardFocusedNoteID == ids[2])
        #expect(s.selectionNumbers == [ids[1]: 1, ids[3]: 2])
        f.send(kVK_ANSI_KeypadEnter)
        #expect(f.inserted?.text == "1. B\n2. D")
        #expect(f.inserted?.ids == [ids[1], ids[3]])
        f.send(kVK_Escape)
        #expect(s.selectedNoteIDs.isEmpty)
        #expect(s.keyboardFocusedNoteID == ids[2])
        f.send(kVK_Return, .command)
        f.send(kVK_Return, .command)
        #expect(s.selectedNoteIDs.isEmpty)
        f.send(kVK_Return, .command)
        f.send(kVK_Escape)
        #expect(s.selectedNoteIDs.isEmpty)
        #expect(s.actionNotes.map(\.id) == [ids[2]])
        #expect(!f.controller.panel.isVisible)
    }

    @Test func editAndPaletteUseFocusRegardlessOfChecks() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let ids = try ["A", "B", "C"].map { try #require(s.appendNote(content: $0, sourceApp: nil)).id }
        f.send(kVK_UpArrow)
        for count in 0...2 {
            #expect(s.selectedNoteIDs.count == count)
            let checks = s.selectedNoteIDs
            let focus = ids[2 - count]
            #expect(f.edit())
            #expect(s.editingNoteID == focus)
            #expect(s.inlineEditDraft == s.note(for: focus)?.content)
            s.inlineEditDraft = "Discard"
            #expect(!f.edit())
            #expect(s.inlineEditDraft == "Discard")
            f.send(kVK_Escape)
            #expect(!s.isEditing)
            #expect(s.note(for: focus)?.content != "Discard")
            f.send(kVK_ANSI_K, .command)
            let index = try #require(s.currentActionPaletteItems(targetAppName: nil).firstIndex { $0.id == "note.edit" })
            for _ in 0..<index { f.send(kVK_DownArrow) }
            f.send(kVK_Return)
            #expect(!s.isActionPaletteOpen)
            #expect(s.editingNoteID == focus)
            try #require(f.controller.panel.makeFirstResponder(f.editor))
            f.editor.string = s.inlineEditDraft
            f.editor.insertText("Edited \(count)", replacementRange: NSRange(location: 0, length: f.editor.string.utf16.count))
            #expect(!f.send(kVK_Return, .shift))
            #expect(f.send(kVK_Return))
            #expect(!s.isEditing)
            #expect(StashStore(storageDirectory: f.directory).note(for: focus)?.content == "Edited \(count)")
            #expect(s.selectedNoteIDs == checks)
            f.send(kVK_Return, .command)
            f.send(kVK_UpArrow)
        }
    }

    @Test func composerDraftIMEAndPreviewAreProtected() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        #expect(f.edit())
        #expect(!s.isEditing)
        #expect(s.statusBanner != nil)
        let note = try #require(s.appendNote(content: "A", sourceApp: nil))
        f.composer.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: 0, length: 0))
        try #require(f.composer.hasMarkedText())
        #expect(!f.edit())
        #expect(!f.send(kVK_Return, .command))
        #expect(!f.send(kVK_Escape))
        #expect(!s.isEditing)
        f.composer.unmarkText()
        f.composer.string = "Draft"
        s.composerText = "Draft"
        #expect(!f.edit())
        #expect(s.composerText == "Draft")
        #expect(!s.isEditing)
        f.composer.string = ""
        s.composerText = ""
        #expect(f.edit())
        #expect(s.editingNoteID == note.id)
        try #require(f.controller.panel.makeFirstResponder(f.editor))
        f.editor.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: 0, length: 0))
        try #require(f.editor.hasMarkedText())
        #expect(!f.send(kVK_Return))
        #expect(!f.send(kVK_Escape))
        #expect(!f.edit())
        #expect(s.isEditing)
        f.editor.unmarkText()
        f.send(kVK_Escape)
        #expect(s.note(for: note.id) == note)
        f.send(kVK_Space)
        #expect(s.previewNoteID == note.id)
        f.send(kVK_ANSI_E, .command)
        #expect(!s.isEditing)
        #expect(s.previewNoteID == note.id)
        f.send(kVK_Escape)
        f.send(kVK_ANSI_K, .command)
        #expect(f.edit())
        #expect(s.editingNoteID == note.id)
        #expect(!s.isActionPaletteOpen)
    }

    @Test func keepEditsLastFromEmptyComposerAndPreservesDraftOnListEdit() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let first = try #require(s.addTodo(title: "First"))
        let last = try #require(s.addTodo(title: "Last"))
        s.showPage(.shelf, focusComposer: true)
        s.todoComposerText = "Draft"
        #expect(!f.edit())
        #expect(!s.isEditing)
        s.todoComposerText = ""
        #expect(f.edit())
        #expect(s.editingTodoID == last.id)
        f.send(kVK_Escape)
        s.todoComposerText = "Draft"
        f.send(kVK_UpArrow)
        #expect(f.edit())
        #expect(s.editingTodoID == first.id)
        try #require(f.controller.panel.makeFirstResponder(f.editor))
        f.editor.insertText("New title", replacementRange: NSRange(location: 0, length: 0))
        f.send(kVK_Return)
        #expect(s.todoComposerText == "Draft")
        #expect(StashStore(storageDirectory: f.directory).document.todos.map(\.title) == ["New title", "Last"])
    }

    @Test func checksSurviveComposerBoundaryAndDeleteNeverUsesUnrelatedFocus() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let first = try #require(s.appendNote(content: "First", sourceApp: nil))
        let last = try #require(s.appendNote(content: "Last", sourceApp: nil))
        f.send(kVK_UpArrow)
        f.send(kVK_UpArrow)
        f.send(kVK_Return, .command)
        f.send(kVK_DownArrow)
        f.send(kVK_DownArrow)
        #expect(s.keyboardFocusedNoteID == nil)
        #expect(s.selectedNoteIDs == [first.id])
        try #require(f.controller.panel.makeFirstResponder(f.composer))
        #expect(!f.send(kVK_Return))
        #expect(f.inserted == nil)
        f.send(kVK_UpArrow)
        #expect(s.keyboardFocusedNoteID == last.id)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        s.copyNotes(asList: false, to: board)
        #expect(board.string(forType: .string) == "First")
        f.send(kVK_Delete, .command)
        #expect(s.document.notes == [last])
        #expect(s.selectedNoteIDs.isEmpty)
        s.copyNotes(asList: false, to: board)
        #expect(board.string(forType: .string) == "Last")
        #expect(s.undoLastChange())
        #expect(s.document.notes == [first, last])
    }

    @Test func failedInlineSaveKeepsDraftAndChecks() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let note = try #require(s.appendNote(content: "Original", sourceApp: nil))
        f.send(kVK_UpArrow)
        f.send(kVK_Return, .command)
        #expect(f.edit())
        try #require(f.controller.panel.makeFirstResponder(f.editor))
        f.editor.string = "Unsaved"
        let other = StashStore(storageDirectory: f.directory)
        try #require(other.appendNote(content: "Concurrent", sourceApp: nil) != nil)
        f.send(kVK_Return)
        #expect(s.isEditing)
        #expect(s.inlineEditDraft == "Unsaved")
        #expect(s.note(for: note.id) == note)
        #expect(s.selectedNoteIDs == [note.id])
        f.send(kVK_Escape)
        #expect(!s.isEditing)
        #expect(s.selectedNoteIDs == [note.id])
    }

    @Test func imageDraftAndHeaderCannotAccidentallyEditLastCard() throws {
        let f = try Fixture()
        defer { f.close() }
        let s = f.store
        let note = try #require(s.appendNote(content: "Original", sourceApp: nil))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        board.setData(bitmap.tiffRepresentation, forType: .tiff)
        #expect(s.pasteComposerImage(from: board))
        let image = try #require(s.composerImage)
        #expect(!f.edit())
        #expect(!s.isEditing)
        f.send(kVK_UpArrow)
        #expect(f.edit())
        #expect(s.editingNoteID == note.id)
        f.send(kVK_Escape)
        #expect(s.composerImage?.png == image.png)
        f.send(kVK_Tab)
        #expect(s.isPageHeaderFocused)
        #expect(f.edit())
        #expect(!s.isEditing)
        #expect(s.composerImage?.png == image.png)
    }
}
