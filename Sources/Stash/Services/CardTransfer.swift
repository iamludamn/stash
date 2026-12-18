import AppKit

// Keep the original PNG available immediately. TIFF can be tens of MB for a
// screenshot, so convert only when a destination specifically requests it.
private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    let png: Data
    init(_ png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff, let tiff = NSImage(data: png)?.tiffRepresentation {
            item.setData(tiff, forType: type)
        }
    }
}

extension StashStore {
    /// Immutable card and image snapshots shared by Copy, Return and delayed cleanup.
    struct InsertPayload {
        let notes: [StashNote]
        let images: [UUID: Data]
        let numbered: Bool

        var ids: Set<UUID> { Set(notes.map(\.id)) }
        var imageData: Data? { notes.count == 1 ? images[notes[0].id] : nil }
        var isImageBatch: Bool { notes.count > 1 && !images.isEmpty }
        var separator: String { numbered ? "\n" : "\n\n" }

        private func label(_ index: Int) -> String {
            let note = notes[index]
            // Keep large videos on disk. Text editors receive a usable local path with the prompt.
            let content = [note.content, note.videoURL?.path].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            return (numbered ? "\(index + 1). " : "") + content
        }

        // The image ordinal refers to the attachment tray, not the card number.
        private var lines: [String] {
            var ordinal = 0
            return notes.indices.map { index in
                let line = label(index)
                if isImageBatch, images[notes[index].id] != nil {
                    ordinal += 1
                    return line + (notes[index].content.isEmpty ? "" : " ") + "[Image \(ordinal)]"
                }
                return line
            }
        }

        var text: String {
            lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: separator)
        }

        var richText: NSAttributedString {
            let result = NSMutableAttributedString(string: "")
            for (index, note) in notes.enumerated() {
                let prefix = index == 0 ? "" : separator
                result.append(NSAttributedString(string: prefix + label(index)))
                if let image = images[note.id] {
                    if !note.content.isEmpty { result.append(NSAttributedString(string: "\n")) }
                    let file = FileWrapper(regularFileWithContents: image)
                    file.preferredFilename = "Image-\(index + 1).png"
                    result.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: file)))
                }
            }
            return result
        }

        private var html: String {
            let rows = notes.indices.map { index in
                let note = notes[index]
                var row = label(index).replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .replacingOccurrences(of: "\n", with: "<br>")
                if let image = images[note.id] {
                    if !note.content.isEmpty { row += "<br>" }
                    row += "<img src=\"data:image/png;base64,\(image.base64EncodedString())\">"
                }
                return row
            }
            return "<meta charset=\"utf-8\"><div>" + rows.joined(separator: numbered ? "<br>" : "<br><br>") + "</div>"
        }

        // Editors choose one representation. Avoid building two complete
        // documents (including base64 copies) for a PNG or plain text paste.
        private final class DocumentProvider: NSObject, NSPasteboardItemDataProvider {
            let payload: InsertPayload
            init(_ payload: InsertPayload) { self.payload = payload }

            func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                            provideDataForType type: NSPasteboard.PasteboardType) {
                switch type {
                case .html:
                    item.setString(payload.html, forType: type)
                case .rtfd:
                    let rich = payload.richText
                    if let data = rich.rtfd(from: NSRange(location: 0, length: rich.length)) {
                        item.setData(data, forType: type)
                    }
                default: break
                }
            }
        }

        @MainActor static func writeImage(_ png: Data, to board: NSPasteboard) -> Bool {
            let item = NSPasteboardItem()
            guard item.setData(png, forType: .png) else { return false }
            item.setDataProvider(TIFFProvider(png), forTypes: [.tiff])
            board.clearContents()
            return board.writeObjects([item])
        }

        /// Put the entire document on the first item. Image-only receivers
        /// enumerate the same ordered items as standalone PNGs.
        @MainActor func write(to board: NSPasteboard) -> Bool {
            // Some editors prefer the rich document over its embedded image.
            if let imageData, text.isEmpty { return Self.writeImage(imageData, to: board) }
            let first = NSPasteboardItem()
            var items = [first]
            let plain = text
            if !images.isEmpty {
                guard first.setDataProvider(DocumentProvider(self), forTypes: [.rtfd, .html]) else { return false }
                for (index, image) in notes.compactMap({ images[$0.id] }).enumerated() {
                    let item = index == 0 ? first : NSPasteboardItem()
                    guard item.setData(image, forType: .png) else { return false }
                    if index > 0 { items.append(item) }
                }
            }
            if !plain.isEmpty, !first.setString(plain, forType: .string) { return false }
            guard !first.types.isEmpty else { return false }
            board.clearContents()
            return board.writeObjects(items)
        }
    }
}

extension StashStore.InsertPayload {
    enum Step {
        case text(String)
        case image(Data)
        case document
    }

    func usesSeparateAttachments(in bundleID: String?) -> Bool {
        isImageBatch && bundleID == "com.t3tools.t3code"
    }

    /// T3 reads files from clipboardData.items. Chromium can expose just the
    /// first PNG, so send a text run ending at each image, then that PNG alone.
    func steps(for bundleID: String?) -> [Step] {
        if let imageData {
            return text.isEmpty ? [.image(imageData)] : [.image(imageData), .text(text)]
        }
        guard isImageBatch else { return [.text(text)] }
        guard usesSeparateAttachments(in: bundleID) else { return [.document] }
        var steps: [Step] = []
        var pending = ""
        for (index, line) in lines.enumerated() {
            if index > 0 { pending += separator }
            pending += line
            if let image = images[notes[index].id] {
                steps.append(.text(pending))
                steps.append(.image(image))
                pending = ""
            }
        }
        if !pending.isEmpty { steps.append(.text(pending)) }
        return steps
    }

    /// Verify the inserted span, including actual attachment attributes.
    /// A replacement character or matching caption alone is not a receipt.
    func matchesInsertion(_ actual: NSAttributedString) -> Bool {
        let expected: NSAttributedString
        if let imageData {
            let file = FileWrapper(regularFileWithContents: imageData)
            let value = NSMutableAttributedString(attachment: NSTextAttachment(fileWrapper: file))
            value.append(NSAttributedString(string: text))
            expected = value
        } else {
            expected = richText
        }
        guard actual.length == expected.length, actual.string == expected.string else { return false }
        var count = 0
        expected.enumerateAttribute(.attachment, in: NSRange(location: 0, length: expected.length)) { value, range, _ in
            guard let file = value as? NSTextAttachment else { return }
            let attributes = actual.attributes(at: range.location, effectiveRange: nil)
            if let attachment = attributes[.attachment] as? NSTextAttachment {
                if attachment.fileWrapper?.regularFileContents == file.fileWrapper?.regularFileContents { count += 1 }
            // Accessibility supplies an AXUIElement instead of a file wrapper.
            } else if let element = attributes[NSAttributedString.Key("AXAttachment")],
                      CFGetTypeID(element as CFTypeRef) == AXUIElementGetTypeID() {
                count += 1
            }
        }
        return count == images.count
    }
}
