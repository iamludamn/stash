import AppKit
import Testing
@testable import Stash

@MainActor
struct PreviewTests {
    @Test func desktopHintsShareTheLowerCenterOfTheVisibleDisplay() {
        for screen in [CGRect(x: 0, y: 80, width: 1440, height: 800),
                       CGRect(x: -1920, y: -540, width: 1920, height: 1080)] {
            for size in [CGSize(width: 155, height: 49), CGSize(width: 412, height: 55)] {
                let frame = FloatingPanelController.hudFrame(for: size, in: screen)
                #expect(frame.midX == screen.midX)
                #expect(frame.midY == screen.minY + screen.height * 0.30)
                #expect(frame.size == size)
                #expect(screen.contains(frame))
            }
        }
    }

    @Test func imageFitsAndCentersOnThePanelDisplay() {
        let screen = CGRect(x: -1920, y: 1169, width: 1920, height: 1080)
        for size in [CGSize(width: 2100, height: 440), CGSize(width: 320, height: 800)] {
            let rect = ImagePreviewPanel.imageRect(for: size, in: screen)
            #expect(abs(rect.midX - screen.midX) < 0.01)
            #expect(abs(rect.midY - screen.midY) < 0.01)
            #expect(abs(rect.width / rect.height - size.width / size.height) < 0.001)
            #expect(screen.contains(rect))
            #expect(abs(rect.width - screen.width * 0.82) < 0.01 ||
                    abs(rect.height - screen.height * 0.76) < 0.01)
        }
        #expect(ImagePreviewPanel.imageRect(for: .zero, in: screen) == .zero)
    }

    @Test func browsingBetweenImageAndTextOnlyShowsTheImageWindowForAScreenshot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let text = try #require(store.appendNote(content: "Text", sourceApp: nil))
        let shot = try #require(store.appendScreenshot(pngData: data, caption: "Caption"))
        store.selectNote(shot.id)
        var imageVisible: [Bool] = []
        store.onPreviewChange = { imageVisible.append($0?.image != nil) }

        store.showPreview(shot.id)
        store.stepPreview(up: true)
        #expect(store.previewNoteID == text.id)
        store.stepPreview(up: false)
        store.closePreview()
        store.closePreview()
        #expect(imageVisible == [true, false, true, false])
        #expect(store.keyboardFocusedNoteID == shot.id)
        #expect(store.selectedNoteIDs == [shot.id])

        let url = try #require(store.imageURL(for: shot))
        try FileManager.default.removeItem(at: url)
        store.showPreview(shot.id)
        #expect(store.preview?.image == nil)
        #expect(store.preview?.note.content == "Caption")
    }
}
