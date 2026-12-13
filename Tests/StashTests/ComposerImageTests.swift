import AppKit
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
        image.setColor(.red, atX: 0, y: 0)
        image.setColor(.blue, atX: 1, y: 0)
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
        board.writeObjects([files[0] as NSURL])
        #expect(store.pasteComposerImage(from: board))
        #expect(store.composerImage != nil)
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
        #expect(store.composerImage?.png == draft.png)
        #expect(store.composerText == "Keep me")
        #expect(store.document.notes.isEmpty)
        store.removeComposerImage()
        #expect(store.composerImage == nil)
        #expect(store.composerText == "Keep me")
    }
}
