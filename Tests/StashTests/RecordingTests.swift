import AppKit
import AVKit
import Testing
@testable import Stash

@MainActor
struct RecordingTests {
    @Test func recordingReviewHasPlaybackAndSavesTheTrimmedPrompt() throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).mov")
        let review = CaptureWindowController(media: .recording(url))
        let root = try #require(review.window.contentView)
        let player = try #require(root.subviews.compactMap { $0 as? AVPlayerView }.first)
        #expect(player.controlsStyle == .inline)
        #expect(!root.subviews.contains { $0 is AnnotateCanvas })
        #expect((player.player?.currentItem?.asset as? AVURLAsset)?.url == url)
        review.note.string = "  Check the animation\n再看一遍  "
        #expect(review.note.handleEditShortcut("a", shifted: false))
        #expect(review.note.selectedRange().length == review.note.string.utf16.count)
        var closed = false
        review.onClose = { closed = true }
        review.onSaveRecording = { _, _ in false }
        review.saveToStash()
        #expect(!closed)
        #expect(review.note.string.contains("再看一遍"))
        review.onSaveRecording = { file, prompt in
            #expect(file == url)
            #expect(prompt == "Check the animation\n再看一遍")
            return true
        }
        review.saveToStash()
        #expect(closed)
        #expect(player.player == nil)
    }

    @Test func screenshotStillUsesTheAnnotationCanvas() throws {
        let image = NSImage(size: .init(width: 80, height: 60))
        let review = CaptureWindowController(media: .screenshot(image), initialCaption: "test")
        defer { review.window.close() }
        let root = try #require(review.window.contentView)
        #expect(root.subviews.contains { $0 is AnnotateCanvas })
        #expect(!root.subviews.contains { $0 is AVPlayerView })
        #expect(review.note.string == "test")
    }

    @Test func recordingSurvivesReloadPromptEditsAndDeletionWithoutCopyingMovie() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "Clip 01.mov")
        try Data("test movie".utf8).write(to: url)
        let store = StashStore(storageDirectory: dir)
        let note = try #require(store.appendRecording(url: url, prompt: "Find the glitch"))
        let reloaded = StashStore(storageDirectory: dir)
        #expect(reloaded.note(for: note.id) == note)
        let markdown = try String(contentsOf: dir.appending(path: "stash.md"), encoding: .utf8)
        #expect(markdown.contains(url.absoluteString))
        let transfer = try #require(reloaded.payloadForInsert(noteID: note.id))
        #expect(transfer.text == "Find the glitch\n" + url.path)
        #expect(transfer.images.isEmpty)
        #expect(reloaded.moveNotesToShelf([note.id]))
        #expect(reloaded.note(for: note.id) == note)
        #expect(reloaded.updateNote(id: note.id, content: ""))
        #expect(reloaded.payloadForInsert(noteID: note.id)?.text == url.path)
        #expect(reloaded.deleteNotes([note.id]))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(reloaded.undoLastChange())
        #expect(reloaded.note(for: note.id)?.availableVideo == url)
        try FileManager.default.removeItem(at: url)
        #expect(reloaded.payloadForInsert(noteID: note.id) == nil)
        #expect(reloaded.note(for: note.id)?.videoURL == url)
        #expect(reloaded.appendRecording(url: url, prompt: "") == nil)
    }
}
