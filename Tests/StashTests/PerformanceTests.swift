import AppKit
import Testing
@testable import Stash

@MainActor
struct PerformanceTests {
    @Test func thumbnailsAreBoundedAndScreenshotEditsUseFreshPixels() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let original = try testPNG(width: 256)
        let note = try #require(store.appendScreenshot(pngData: original, caption: ""))
        let url = try #require(store.imageURL(for: note))
        let loader = ThumbnailLoader()
        let small = await loader.image(at: url, pixels: 64)
        #expect(small?.width == 64)
        #expect(store.imageData(for: note) == original)
        let replacement = try testPNG(width: 32)
        #expect(store.replaceScreenshot(noteID: note.id, pngData: replacement, caption: ""))
        let edited = try #require(store.note(for: note.id))
        let newURL = try #require(store.imageURL(for: edited))
        let updated = await loader.image(at: newURL, pixels: 64)
        #expect(updated?.width == 32)
        #expect(store.undoLastChange())
        #expect(store.imageData(for: note) == original)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EATY_BENCH"] == "1"))
    func queueWorkload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var document = StashDocument()
        document.notes = (0..<1000).map { StashNote(content: "Card \($0) **bold** and `inline code` " + String(repeating: "测试 ", count: 25)) }
        try JSONEncoder().encode(document).write(to: directory.appendingPathComponent("stash.json"))
        let store = StashStore(storageDirectory: directory)
        let clock = ContinuousClock()
        for round in 1...3 {
            var count = 0
            let format = clock.measure {
                for _ in 0..<20 {
                    for note in document.notes.prefix(100) { count += queueTypography(note.content).runs.count }
                }
            }
            let selection = clock.measure {
                for note in document.notes.prefix(200) {
                    store.selectNote(note.id)
                    count += store.actionNotes.count
                }
            }
            let save = clock.measure {
                for _ in 0..<10 { if store.appendNote(content: "New", sourceApp: nil) != nil { count += 1 } }
            }
            #expect(store.document.notes.count == 1000 + round * 10)
            print("BENCH format=\(format) selection=\(selection) save=\(save) check=\(count)")
        }
    }
}
