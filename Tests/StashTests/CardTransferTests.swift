import AppKit
import Testing
@testable import Stash

@MainActor
func testPNG(width: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 1, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ))
    let pixels = try #require(bitmap.bitmapData)
    pixels.initialize(repeating: 255, count: bitmap.bytesPerRow)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@MainActor
struct CardTransferTests {
    @Test func singleImageCopiesAsAnImageAndSendsWithoutAnInlineReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let png = try testPNG(width: 4)
        let note = try #require(store.appendScreenshot(pngData: png, caption: ""))
        store.selectNote(note.id)
        store.copyNotes(asList: false, to: board)
        #expect(board.data(forType: .png) == png)
        #expect(board.data(forType: .tiff) != nil)
        #expect(board.availableType(from: [.rtfd, .html, .string]) == nil)
        #expect(store.document.notes == [note])
        let payload = try #require(store.payloadForReturn())
        let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: "com.t3tools.t3code",
            appName: "T3", focused: { true }, paste: { board.data(forType: .png) == png }, receipt: { nil })
        guard case .sentImage = result else { Issue.record("Expected image dispatch"); return }
        #expect(store.deleteNotes(store.unchangedIDs(afterSending: payload), action: "Inserted"))
        #expect(store.visibleNotes.isEmpty)
        store.showRecentlyRemoved()
        #expect(store.restoreRemovedNote(note.id))
        #expect(store.imageData(for: note) == png)
    }

    @Test func imageDispatchRequiresUninterruptedPasteAndNoContraryReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let png = try testPNG(width: 4)
        for caption in ["", "Caption"] {
            let note = try #require(store.appendScreenshot(pngData: png, caption: caption))
            let payload = try #require(store.payloadForInsert(noteID: note.id))
            store.copyImage(for: note, to: board)
            #expect(board.data(forType: .png) == png)
            #expect(board.availableType(from: [.rtfd, .html, .string]) == nil)
            let interrupted = await AccessibilityBridge.deliver(payload, to: board, bundleID: nil,
                appName: "Editor", focused: { true }, paste: { false }, receipt: { nil })
            guard case .incomplete = interrupted else { Issue.record("Failed dispatch"); return }
            let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: nil,
                appName: "Editor", focused: { true }, paste: { true },
                receipt: { caption.isEmpty ? NSAttributedString(string: "unexpected") : nil })
            guard case .unconfirmed = result else { Issue.record("Expected cards kept"); return }
        }
    }

    private func sample(_ store: StashStore) throws -> StashStore.InsertPayload {
        store.appendScreenshot(pngData: try testPNG(width: 2), caption: "A <&>\n图")
        store.appendNote(content: "Middle", sourceApp: nil)
        store.appendScreenshot(pngData: try testPNG(width: 4), caption: "")
        store.selectAllVisibleNotes()
        return try #require(store.payloadForReturn())
    }

    @Test func deferredFormatsUseTheCopiedSnapshotAfterCardsChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let image = try testPNG(width: 8)
        let note = try #require(store.appendScreenshot(pngData: image, caption: "Original"))
        store.selectNote(note.id)
        autoreleasepool { store.copyNotes(asList: false, to: board) }
        let edited = try testPNG(width: 16)
        #expect(store.replaceScreenshot(noteID: note.id, pngData: edited, caption: "Edited"))
        #expect(board.data(forType: .png) == image)
        #expect(board.string(forType: .html)?.contains("Original") == true)
        #expect(board.data(forType: .rtfd) != nil)
    }

    @Test func numberedPasteboardSupportsRichEditorsAndSeparateImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let payload = try sample(store)
        store.copyNotes(asList: true, to: board)
        #expect(board.string(forType: .string) == "1. A <&>\n图 [Image 1]\n2. Middle\n3. [Image 2]")
        #expect(store.statusBanner?.contains("Return") == true)
        let html = try #require(board.string(forType: .html))
        #expect(html.contains("1. A &lt;&amp;&gt;<br>图"))
        #expect(html.contains("<br>2. Middle<br>3. <img"))
        let images = html.components(separatedBy: "data:image/png;base64,").dropFirst()
            .compactMap { Data(base64Encoded: String($0.prefix { $0 != "\"" })) }
        let originals = payload.notes.compactMap { payload.images[$0.id] }
        #expect(images == originals)
        #expect(board.pasteboardItems?.compactMap { $0.data(forType: .png) } == originals)
        #expect(board.availableType(from: [.fileURL]) == nil)
        let decoded = try #require(board.readObjects(forClasses: [NSImage.self]) as? [NSImage])
        #expect(decoded.map(\.size.width) == [2, 4])
        let view = NSTextView()
        view.isRichText = true
        view.importsGraphics = true
        try #require(view.readSelection(from: board))
        #expect(view.string == "1. A <&>\n图\n\u{FFFC}\n2. Middle\n3. \u{FFFC}")
        #expect(payload.matchesInsertion(view.attributedString()))
        #expect(!payload.matchesInsertion(NSAttributedString(string: view.string)))
    }

    @Test func t3ReceivesNumberedTextAndIndividualPNGsWithoutClaimingSuccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let payload = try sample(store)
        board.setString("Original", forType: .string)
        var parts: [String] = []
        let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: "com.t3tools.t3code",
            appName: "T3", focused: { true }, paste: {
                if let text = board.string(forType: .string) { parts.append(text) }
                if let png = board.data(forType: .png), let image = NSBitmapImageRep(data: png) {
                    parts.append("PNG \(image.pixelsWide)")
                }
                return true
            }, receipt: { nil })
        guard case .unconfirmed = result else { Issue.record("No image receipt"); return }
        #expect(parts == ["1. A <&>\n图 [Image 1]", "PNG 2", "\n2. Middle\n3. [Image 2]", "PNG 4"])
        #expect(board.string(forType: .string) == "Original")
        #expect(store.document.notes == payload.notes)
    }

    @Test func imageOnlyBatchRequiresAllAttachmentsAndPreservesListOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let a = try #require(store.appendScreenshot(pngData: try testPNG(width: 2), caption: ""))
        let b = try #require(store.appendScreenshot(pngData: try testPNG(width: 4), caption: ""))
        store.selectNote(b.id)
        store.selectNote(a.id, additive: true)
        let payload = try #require(store.payloadForReturn())
        #expect(payload.notes == [a, b])
        #expect(payload.richText.string == "1. \u{FFFC}\n2. \u{FFFC}")
        store.copyNotes(asList: false, to: board)
        #expect(store.statusBanner?.contains("Return") == true)
        let originals = try [testPNG(width: 2), testPNG(width: 4)]
        #expect(board.pasteboardItems?.compactMap { $0.data(forType: .png) } == originals)
        let incomplete = NSMutableAttributedString(attributedString: payload.richText)
        incomplete.removeAttribute(.attachment, range: NSRange(location: incomplete.length - 1, length: 1))
        let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: nil,
            appName: "Native", focused: { true }, paste: { true }, receipt: { incomplete })
        guard case .unconfirmed = result else { Issue.record("Missing second attachment"); return }
        #expect(store.document.notes == [a, b])
        let url = try #require(store.imageURL(for: b))
        try Data([0, 1, 2]).write(to: url)
        let previous = board.changeCount
        store.copyNotes(asList: true, to: board)
        #expect(board.changeCount == previous)
        #expect(store.payloadForReturn() == nil)
    }

    @Test func interruptedDeliveryPreservesClipboardAndCards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let payload = try sample(store)
        for losesFocus in [true, false] {
            board.clearContents()
            board.setString("Original", forType: .string)
            var sent = 0
            let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: "com.t3tools.t3code",
                appName: "T3", focused: { !losesFocus || sent < 2 }, paste: {
                    sent += 1
                    if !losesFocus && sent == 2 {
                        board.clearContents()
                        board.setString("New", forType: .string)
                    }
                    return true
                }, receipt: { payload.richText })
            guard case .incomplete = result else { Issue.record("Interrupted paste"); return }
            #expect(sent == 2)
            #expect(board.string(forType: .string) == (losesFocus ? "Original" : "New"))
            #expect(store.document.notes == payload.notes)
        }
    }

    @Test func nativeReceiptAllowsOnlyUnchangedCardsToBeRemoved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let store = StashStore(storageDirectory: directory)
        let payload = try sample(store)
        let view = NSTextView()
        view.isRichText = true
        view.importsGraphics = true
        let result = await AccessibilityBridge.deliver(payload, to: board, bundleID: nil,
            appName: "Native", focused: { true }, paste: {
                #expect(view.readSelection(from: board))
                store.updateNote(id: payload.notes[0].id, content: "Edited")
                return true
            }, receipt: { view.attributedString() })
        guard case .inserted = result else { Issue.record("Expected verified paste"); return }
        let edited = store.document.notes
        #expect(store.deleteNotes(store.unchangedIDs(afterSending: payload), action: "Inserted"))
        #expect(store.document.notes.map(\.content) == ["Edited"])
        #expect(store.undoLastChange())
        #expect(store.document.notes == edited)
    }
}
