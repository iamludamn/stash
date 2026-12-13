import AppKit
import SwiftUI
import Testing
@testable import Stash

@MainActor
struct ComposerImageTests {
    private func bitmap() throws -> NSBitmapImageRep {
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let pixels = try #require(image.bitmapData)
        for (index, value) in [UInt8(255), 0, 0, 255, 0, 0, 255, 255].enumerated() {
            pixels[index] = value
        }
        return image
    }

    @Test func imageOnlyAndCaptionedCardsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try bitmap()
        for caption in ["", "Caption"] {
            board.clearContents()
            if caption.isEmpty {
                board.setData(image.tiffRepresentation, forType: .tiff)
            } else {
                board.setData(image.representation(using: .png, properties: [:]), forType: .png)
            }
            store.composerText = caption
            #expect(store.pasteComposerImage(from: board))
            let draft = try #require(store.composerImage)
            #expect(draft.preview.size.width > 0)
            #expect(store.submitComposer())
            #expect(!store.composerUndoManager.canUndo)
            #expect(store.composerImage == nil)
            #expect(store.composerText.isEmpty)
            let reloaded = StashStore(storageDirectory: directory)
            let note = try #require(reloaded.document.notes.last)
            reloaded.selectNote(note.id)
            let payload = try #require(reloaded.payloadForReturn())
            #expect(payload.ids == [note.id])
            #expect(payload.text == caption)
            #expect(payload.imageData == draft.png)
            reloaded.copyNotes(asList: false, to: board)
            #expect(board.data(forType: .png) == draft.png)
        }
        #expect(store.document.notes.count == 2)
    }

    @Test func filePasteRejectsMultipleImagesAndAcceptsOne() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = StashStore(storageDirectory: directory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let files = ["one.png", "two.png"].map { directory.appendingPathComponent($0) }
        let png = try #require(try bitmap().representation(using: .png, properties: [:]))
        for file in files { try png.write(to: file) }
        board.writeObjects(files as [NSURL])
        #expect(store.pasteComposerImage(from: board))
        #expect(store.composerImage == nil)
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(files[0].absoluteString, forType: .fileURL)
        item.setString(files[0].path, forType: .string)
        item.setData(Data([1]), forType: .rtfd)
        board.writeObjects([item])
        #expect(store.pasteComposerImage(from: board))
        #expect(store.composerImage != nil)
        #expect(store.composerText.isEmpty)
    }

    @Test func captionAndAttachmentShareEditorUndoWithoutTouchingList() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try #require(try bitmap().representation(using: .png, properties: [:]))
        let note = try #require(store.appendScreenshot(pngData: png, caption: "说明"))
        store.selectNote(note.id)
        store.copyNotes(asList: false, to: board)
        #expect(store.deleteNotes([note.id]))
        let manager = store.composerUndoManager
        manager.groupsByEvent = false
        let view = ComposerTextView(
            text: Binding(get: { store.composerText }, set: { store.composerText = $0 }),
            isFocused: .constant(false), contentHeight: .constant(20), placeholder: "",
            focusTrigger: 0, draftUndoManager: manager, onSubmit: {}
        )
        let coordinator = view.makeCoordinator()
        let editor = SubmittingTextView()
        editor.delegate = coordinator
        editor.isRichText = false
        editor.allowsUndo = true
        #expect(editor.undoManager === manager)
        func sync() {
            coordinator.syncDraft(in: editor, attachmentChanged: true)
        }
        manager.beginUndoGrouping()
        editor.insertText("Draft", replacementRange: NSRange(location: 0, length: 0))
        manager.endUndoGrouping()
        #expect(store.composerText == "Draft")
        manager.beginUndoGrouping()
        #expect(store.pasteComposerImage(from: board))
        sync()
        manager.endUndoGrouping()
        #expect(editor.string == "Draft\n说明")
        manager.beginUndoGrouping()
        store.removeComposerImage()
        sync()
        manager.endUndoGrouping()
        #expect(store.composerImage == nil)
        manager.undo()
        sync()
        #expect(store.composerImage != nil)
        #expect(editor.string == "Draft\n说明")
        manager.undo()
        sync()
        #expect(store.composerImage == nil)
        #expect(editor.string == "Draft")
        manager.undo()
        #expect(store.composerText.isEmpty)
        #expect(store.document.notes.isEmpty)
        #expect(store.canUndo)
        manager.beginUndoGrouping()
        #expect(store.pasteComposerImage(from: board))
        sync()
        manager.endUndoGrouping()
        #expect(store.composerText == "说明")
        #expect(store.submitComposer())
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
        #expect(store.document.notes.first?.content == "说明")
        sync()
        #expect(editor.string.isEmpty)
        #expect(editor.undoManager?.canUndo == false)
    }

    @Test func failedSaveAndSecondPastePreserveDraft() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Ordinary text", forType: .string)
        #expect(!store.pasteComposerImage(from: board))
        store.composerText = "Keep me"
        board.clearContents()
        board.setData(try bitmap().tiffRepresentation, forType: .tiff)
        #expect(store.pasteComposerImage(from: board))
        let draft = try #require(store.composerImage)
        #expect(store.pasteComposerImage(from: board))
        #expect(store.composerImage?.preview === draft.preview)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: store.shotsDirectory)
        try Data().write(to: store.shotsDirectory)
        #expect(!store.submitComposer())
        #expect(store.composerUndoManager.canUndo)
        #expect(store.composerImage?.png == draft.png)
        #expect(store.composerText == "Keep me")
        #expect(store.document.notes.isEmpty)
        store.removeComposerImage()
        #expect(store.composerImage == nil)
        #expect(store.composerText == "Keep me")
    }
}
