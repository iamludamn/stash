import AppKit
import Testing
@testable import Stash

@MainActor
struct SelectionTests {
    @Test func delayedPasteRemovesOnlyUnchangedCardsAndUndoesAsOneBatch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let edited = try #require(store.appendNote(content: "Old", sourceApp: nil))
        let first = try #require(store.appendNote(content: "A", sourceApp: nil))
        let last = try #require(store.appendNote(content: "B", sourceApp: nil))
        store.selectAllVisibleNotes()
        let sent = try #require(store.payloadForReturn())
        #expect(sent.text == "1. Old\n2. A\n3. B")
        try #require(store.updateNote(id: edited.id, content: "New"))
        let beforeCallback = store.document.notes
        let unchanged = store.unchangedIDs(afterSending: sent)
        #expect(unchanged == [first.id, last.id])
        try #require(store.deleteNotes(unchanged, action: "Inserted"))
        #expect(StashStore(storageDirectory: directory).document.notes.map(\.content) == ["New"])
        #expect(store.unchangedIDs(afterSending: sent).isEmpty)
        try #require(store.undoLastChange())
        #expect(StashStore(storageDirectory: directory).document.notes == beforeCallback)
    }

    @Test func delayedPasteProtectsActiveEditsAndReplacedImageBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let photo = try #require(store.appendScreenshot(pngData: try testPNG(width: 2), caption: "Photo"))
        store.selectNote(photo.id)
        let sent = try #require(store.payloadForReturn())
        #expect(store.unchangedIDs(afterSending: sent) == [photo.id])
        store.beginInlineEdit()
        store.inlineEditDraft = "Editing"
        #expect(store.unchangedIDs(afterSending: sent).isEmpty)
        store.cancelInlineEdit()
        let url = try #require(store.imageURL(for: photo))
        try Data([2]).write(to: url)
        #expect(store.unchangedIDs(afterSending: sent).isEmpty)
    }

    @Test func previewPreservesDiscontinuousSelectionAndUsesFocusedCard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: String(repeating: "文", count: 65), sourceApp: nil))
        let middle = try #require(store.appendNote(content: "Middle", sourceApp: nil))
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))
        store.selectNote(first.id)
        let actions = store.currentActionPaletteItems(targetAppName: nil).map(\.id)
        #expect(actions.contains("note.expand"))
        #expect(actions.contains("panel.recent"))
        #expect(!actions.contains("note.popInsert"))
        store.selectNote(last.id, additive: true)
        store.selectNote(middle.id, additive: true)
        store.toggleFocusedNoteSelection()
        let focused = try #require(store.keyboardFocusedNoteID)
        store.showPreview(focused)
        #expect(store.previewNoteID == middle.id)
        store.closePreview()
        #expect(store.keyboardFocusedNoteID == middle.id)
        #expect(store.payloadForInsert(noteID: focused)?.ids == [middle.id])
        let payload = try #require(store.payloadForReturn())
        #expect(payload.ids == [first.id, last.id])
        #expect(payload.text == "1. \(first.content)\n2. Last")
        #expect(store.selectedNotesInOrder().map(\.id) == [first.id, last.id])
        store.showPreview(first.id)
        store.showPage(.shelf)
        #expect(store.previewNoteID == nil)
    }

    @Test func mixedSelectionNeverPastesSkippedFocus() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let image = try #require(store.appendScreenshot(pngData: try testPNG(width: 2), caption: "Photo"))
        let text = try #require(store.appendNote(content: "Text", sourceApp: nil))
        let skipped = try #require(store.appendNote(content: "Skipped", sourceApp: nil))
        let original = store.document
        store.selectNote(image.id)
        store.selectNote(skipped.id, range: true)
        store.toggleFocusedNoteSelection()
        #expect(store.selectedNoteIDs == [image.id, text.id])
        #expect(store.keyboardFocusedNoteID == skipped.id)
        #expect(store.payloadForReturn()?.ids == [image.id, text.id])
        #expect(store.payloadForReturn()?.text == "1. Photo [Image 1]\n2. Text")
        #expect(store.document == original)
        store.toggleFocusedNoteSelection()
        #expect(store.payloadForReturn()?.ids == [image.id, text.id, skipped.id])
        store.selectNote(image.id)
        store.selectNote(skipped.id, additive: true)
        store.toggleFocusedNoteSelection()
        #expect(store.payloadForReturn()?.ids == [image.id])
        #expect(store.payloadForReturn()?.imageData == store.imageData(for: image))
    }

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
        #expect(actions.contains("note.edit"))
        #expect(store.editTargetID == middle.id)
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
        let image = try testPNG(width: 3)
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

    @Test func keyboardRangeExpandsAndContractsAroundTheAnchor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        let middle = try #require(store.appendNote(content: "Middle", sourceApp: nil))
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))

        #expect(store.moveKeyboardFocus(up: true, fromComposer: true))
        #expect(store.selectedNoteIDs.isEmpty)
        #expect(store.keyboardFocusedNoteID == last.id)
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, extendingSelection: true))
        #expect(store.selectedNoteIDs == [middle.id, last.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, extendingSelection: true))
        #expect(store.selectedNoteIDs == [first.id, middle.id, last.id])
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, extendingSelection: true))
        #expect(store.selectedNoteIDs == [middle.id, last.id])
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, extendingSelection: true))
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, extendingSelection: true))
        #expect(store.selectedNoteIDs == [last.id])
    }

    @Test func keyboardCanBuildADiscontinuousSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        let middle = try #require(store.appendNote(content: "Middle", sourceApp: nil))
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))

        #expect(store.moveKeyboardFocus(up: true, fromComposer: true, addingToSelection: true))
        #expect(store.selectedNoteIDs == [last.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        #expect(store.selectedNoteIDs == [middle.id, last.id])
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, addingToSelection: true))
        #expect(store.keyboardFocusedNoteID == last.id)
        #expect(store.selectedNoteIDs == [last.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        store.toggleFocusedNoteSelection()
        #expect(store.keyboardFocusedNoteID == middle.id)
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        #expect(store.selectedNoteIDs == [first.id, last.id])
        store.toggleFocusedNoteSelection()
        #expect(store.keyboardFocusedNoteID == first.id)
        store.toggleFocusedNoteSelection()
        #expect(store.selectedNoteIDs == [first.id, last.id])
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, addingToSelection: true))
        #expect(store.moveKeyboardFocus(up: false, fromComposer: false, addingToSelection: true))
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        #expect(store.selectedNoteIDs == [first.id, middle.id, last.id])
        #expect(store.moveKeyboardFocus(up: true, fromComposer: false, addingToSelection: true))
        #expect(store.selectedNoteIDs == [first.id, last.id])
    }

    @Test func numbersMatchCopyOrderAndCopiesKeepTheCards() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "First", sourceApp: nil))
        _ = store.appendNote(content: "Skipped", sourceApp: nil)
        let last = try #require(store.appendNote(content: "Last", sourceApp: nil))
        let before = store.document
        store.selectNote(last.id)
        #expect(store.selectionNumbers.isEmpty)
        store.selectNote(first.id, additive: true)
        #expect(store.selectionNumbers == [first.id: 1, last.id: 2])

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        store.copyNotes(asList: false, to: board)
        #expect(board.string(forType: .string) == "First\n\nLast")
        store.copyNotes(asList: true, to: board)
        #expect(board.string(forType: .string) == "1. First\n2. Last")
        let action = store.currentActionPaletteItems(targetAppName: nil).first { $0.id == "note.copyList" }
        #expect(action?.title == "Copy as Numbered List")
        let payload = try #require(store.payloadForReturn())
        #expect(payload.text == board.string(forType: .string))
        #expect(payload.ids == [first.id, last.id])
        #expect(payload.imageData == nil)
        #expect(store.copyFeedbackID == 2)
        #expect(store.document == before)
        #expect(store.selectedNoteIDs == [first.id, last.id])
        #expect(store.keyboardFocusedNoteID == first.id)
        #expect(store.deleteNotes(payload.ids, action: "Inserted"))
        #expect(store.document.notes.map(\.content) == ["Skipped"])
        #expect(store.undoLastChange())
        store.selectNote(last.id)
        #expect(store.payloadForReturn()?.text == "Last")
        #expect(store.selectionNumbers.isEmpty)
    }

    @Test func copyWritesTextAndImagesAsOneRichPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let png = try testPNG(width: 2)
        let other = try testPNG(width: 4)
        let first = try #require(store.appendScreenshot(pngData: png, caption: "Caption"))
        let second = try #require(store.appendNote(content: "Text", sourceApp: nil))
        let third = try #require(store.appendScreenshot(pngData: other, caption: ""))
        store.selectNote(first.id)
        store.selectNote(third.id, range: true)
        #expect(store.selectedNoteIDs.contains(second.id))
        #expect(store.payloadForReturn()?.ids == [first.id, second.id, third.id])
        #expect(store.payloadForReturn()?.images == [first.id: png, third.id: other])
        #expect(store.currentActionPaletteItems(targetAppName: nil).contains { $0.id == "note.copyList" })

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        store.copyNotes(asList: false, to: pasteboard)
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items.first?.string(forType: .string) == "Caption [Image 1]\n\nText\n\n[Image 2]")
        let rtfd = try #require(items.first?.data(forType: .rtfd))
        let richText = try NSAttributedString(data: rtfd, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
        #expect(richText.string == "Caption\n\u{FFFC}\n\nText\n\n\u{FFFC}")
        var images: [Data] = []
        richText.enumerateAttribute(.attachment, in: NSRange(location: 0, length: richText.length)) { value, _, _ in
            if let image = (value as? NSTextAttachment)?.fileWrapper?.regularFileContents {
                images.append(image)
            }
        }
        #expect(images == [png, other])
        #expect(store.document.notes == [first, second, third])
        #expect(store.selectedNoteIDs == [first.id, second.id, third.id])
    }

    @Test func missingImagesRejectTheWholeBatchBeforeWriting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let first = try #require(store.appendNote(content: "Caption", imagePath: "missing.png", sourceApp: nil))
        let next = try #require(store.appendNote(content: "", imagePath: "also-missing.png", sourceApp: nil))
        store.selectNote(first.id)
        #expect(store.payloadForInsert() == nil)
        store.selectNote(next.id, additive: true)
        let actions = store.currentActionPaletteItems(targetAppName: "Test").map(\.id)
        #expect(!actions.contains("note.copyImage"))
        #expect(actions.contains("note.copyList"))
        #expect(actions.contains("note.copy"))
        #expect(actions.contains("note.popInsert"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        #expect(store.payloadForReturn() == nil)
        #expect(store.payloadForInsert() == nil)
        store.copyNotes(asList: true, to: board)
        #expect(board.string(forType: .string) == "Original")
        store.copyNotes(asList: false, to: board)
        #expect(store.copyFeedbackID == 0)
        #expect(store.document.notes.count == 2)
    }
}
