import AppKit
import Foundation
import Observation

struct StashActionItem: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    var isDestructive: Bool = false
}

@MainActor
@Observable
final class StashStore {
    struct Preview {
        let note: StashNote
        let image: NSImage?
    }

    var document: StashDocument
    var selectedNoteIDs: Set<UUID> = []
    var lastSelectedNoteID: UUID?
    private var keyboardSelectionSteps: [(from: UUID, to: UUID, added: Bool)] = []
    var completingNotes: [UUID: Date] = [:]
    var keyboardFocusedNoteID: UUID?
    var keyboardFocusedTodoID: UUID?
    var isPageHeaderFocused: Bool = false
    var expandedNoteIDs: Set<UUID> = []
    private(set) var editingNoteID: UUID?
    var inlineEditDraft = ""
    private(set) var copyFeedbackID = 0
    private(set) var actionFeedbackID = 0
    private(set) var preview: Preview? {
        didSet { onPreviewChange?(preview) }
    }
    @ObservationIgnored var onPreviewChange: ((Preview?) -> Void)?
    var previewNoteID: UUID? { preview?.note.id }
    private(set) var removedNotes: [StashNote]?
    var pasteTargetName: String?

    // Contextual Cmd+K Action Palette
    var isShowingShortcutHints = false
    var isActionPaletteOpen: Bool = false
    private var paletteFromComposer = false
    var actionPaletteIndex: Int = 0
    var showCompleted: Bool = false
    var alwaysOnTop: Bool = true
    var clearInputAfterStash: Bool {
        didSet { UserDefaults.standard.set(clearInputAfterStash, forKey: "stash.clearInputAfterStash") }
    }
    var composerText: String = ""
    typealias ComposerImage = (png: Data, preview: NSImage)
    private(set) var composerImage: ComposerImage?
    let composerUndoManager = UndoManager()
    var composerFocusRequestID: Int = 0
    private(set) var stashScrollToEndRequestID: Int = 0

    private(set) var panelPage: PanelPage = .stash
    var todoComposerText: String = ""
    var todoFocusRequestID: Int = 0
    private(set) var editingTodoID: UUID?

    var statusBanner: String?
    private(set) var isStorageCorrupted: Bool = false
    private(set) var storageErrorMessage: String?

    let storageDirectory: URL
    let shotsDirectory: URL
    let jsonFileURL: URL
    let markdownFileURL: URL

    private let changeHistory: LocalChangeHistory
    private var storageRevision: Int64 = 0

    private struct UndoEntry {
        let before: StashDocument
        let after: StashDocument
    }

    private static let undoLimit = 20
    private var undoHistory: [UndoEntry] = []
    var canUndo: Bool { !undoHistory.isEmpty }
    private var bannerTask: Task<Void, Never>?

    init(storageDirectory customDirectory: URL? = nil) {
        let dir: URL
        if let customDirectory {
            dir = customDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = appSupport.appendingPathComponent("Stash", isDirectory: true)
        }
        self.storageDirectory = dir
        self.shotsDirectory = dir.appendingPathComponent("shots", isDirectory: true)
        self.jsonFileURL = dir.appendingPathComponent("stash.json")
        self.markdownFileURL = dir.appendingPathComponent("stash.md")
        self.changeHistory = LocalChangeHistory(url: dir.appendingPathComponent("history.sqlite3"))
        self.document = StashDocument()

        let defaults = UserDefaults.standard
        self.clearInputAfterStash = defaults.object(forKey: "stash.clearInputAfterStash") as? Bool ?? true

        do {
            try FileManager.default.createDirectory(at: shotsDirectory, withIntermediateDirectories: true)
            let snapshot = try changeHistory.loadOrImport {
                do {
                    let data = try Data(contentsOf: jsonFileURL)
                    return try JSONDecoder().decode(StashDocument.self, from: data)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    return StashDocument()
                }
            }
            document = snapshot.document
            storageRevision = snapshot.revision
            writeExports()
        } catch {
            isStorageCorrupted = true
            storageErrorMessage = error.localizedDescription
            statusBanner = "Storage error — original files preserved"
        }
    }

    var visibleNotes: [StashNote] {
        document.notes.filter { note in
            showCompleted || !note.isDone
        }
    }

    var orderedVisibleNoteIDs: [UUID] {
        visibleNotes.map(\.id)
    }

    var completedCount: Int {
        document.notes.filter(\.isDone).count
    }

    // MARK: - Longer-Term Shelf Items

    var visibleTodos: [StashTodo] {
        document.todos
    }

    var completedTodoCount: Int {
        document.todos.filter(\.isDone).count
    }

    func showPage(_ page: PanelPage, focusComposer: Bool = false) {
        panelPage = page
        closePreview()
        clearSelection()
        isPageHeaderFocused = !focusComposer
        cancelInlineEdit()
        closeActionPalette()
        if focusComposer { requestPageComposerFocus() }
    }

    private func requestPageComposerFocus() {
        if panelPage == .stash {
            composerFocusRequestID += 1
        } else {
            todoFocusRequestID += 1
        }
    }

    @discardableResult
    func submitTodoComposer() -> Bool {
        let trimmed = todoComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard addTodo(title: trimmed) != nil else {
            flashStatus("Failed to save item")
            return false
        }
        todoComposerText = ""
        return true
    }

    @discardableResult
    func addTodo(title: String) -> StashTodo? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let todo = StashTodo(title: trimmed)
        document.todos.append(todo)
        guard save(action: "Added to \(PanelPage.shelf.title)") else {
            document.todos.removeAll { $0.id == todo.id }
            return nil
        }
        return todo
    }

    func toggleTodoDone(_ id: UUID) {
        guard let idx = document.todos.firstIndex(where: { $0.id == id }) else { return }
        let snapshot = document
        document.todos[idx].isDone.toggle()
        document.todos[idx].updatedAt = Date()
        let action = document.todos[idx].isDone ? "Completed" : "Marked as undone"
        guard saveUndoableChange(from: snapshot, action: action) else {
            flashStatus("Failed to update item")
            return
        }
        actionFeedbackID += 1
    }

    @discardableResult
    func updateTodo(id: UUID, title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = document.todos.firstIndex(where: { $0.id == id }) else { return false }
        if trimmed.isEmpty {
            return deleteTodo(id)
        }
        guard document.todos[idx].title != trimmed else { return true }
        let snapshot = document
        document.todos[idx].title = trimmed
        document.todos[idx].updatedAt = Date()
        guard saveUndoableChange(from: snapshot, action: "Edited item") else {
            flashStatus("Failed to save item")
            return false
        }
        return true
    }

    @discardableResult
    func deleteTodo(_ id: UUID) -> Bool {
        guard document.todos.contains(where: { $0.id == id }) else { return false }
        let snapshot = document
        document.todos.removeAll { $0.id == id }
        guard saveUndoableChange(from: snapshot, action: "Deleted") else {
            flashStatus("Failed to delete item")
            return false
        }
        if editingTodoID == id {
            editingTodoID = nil
        }
        if keyboardFocusedTodoID == id {
            keyboardFocusedTodoID = nil
        }
        return true
    }

    @discardableResult
    func clearCompletedTodos() -> Bool {
        guard document.todos.contains(where: \.isDone) else { return false }
        let snapshot = document
        document.todos.removeAll { $0.isDone }
        guard saveUndoableChange(from: snapshot, action: "Cleared completed items") else {
            flashStatus("Failed to clear completed items")
            return false
        }
        return true
    }

    /// Copy screenshot captions without moving the original images.
    @discardableResult
    func moveNotesToShelf(_ ids: Set<UUID>) -> Bool {
        let notes = document.notes.filter { ids.contains($0.id) }
        guard !notes.isEmpty else { return false }
        let titles = notes.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard titles.allSatisfy({ !$0.isEmpty }) else { return false }

        let snapshot = document
        let movedIDs = Set(notes.filter { $0.imagePath == nil }.map(\.id))
        document.todos.append(contentsOf: zip(notes, titles).map { StashTodo(title: $1, isDone: $0.isDone) })
        document.notes.removeAll { movedIDs.contains($0.id) }
        let action = movedIDs.isEmpty ? "Copied caption to \(PanelPage.shelf.title)" : "Moved to \(PanelPage.shelf.title)"
        guard saveUndoableChange(from: snapshot, action: action) else {
            flashStatus("Failed to move to \(PanelPage.shelf.title)")
            return false
        }

        selectedNoteIDs.subtract(movedIDs)
        expandedNoteIDs.subtract(movedIDs)
        if let id = keyboardFocusedNoteID, movedIDs.contains(id) { keyboardFocusedNoteID = nil }
        return true
    }

    @discardableResult
    func moveTodoToStash(_ todoID: UUID) -> Bool {
        guard let todo = document.todos.first(where: { $0.id == todoID }) else { return false }
        let snapshot = document

        document.todos.removeAll { $0.id == todoID }
        document.notes.append(StashNote(content: todo.title, isDone: false, sourceApp: PanelPage.shelf.title))

        guard saveUndoableChange(from: snapshot, action: "Moved to \(PanelPage.stash.title)") else {
            flashStatus("Failed to move to \(PanelPage.stash.title)")
            return false
        }
        if editingTodoID == todoID { editingTodoID = nil }
        if keyboardFocusedTodoID == todoID { keyboardFocusedTodoID = nil }
        return true
    }

    // MARK: - Composer & Capture

    /// Return false to let the text view handle ordinary text pastes.
    func pasteComposerImage(from board: NSPasteboard) -> Bool {
        let types: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg")]
        let file = (board.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: ["public.image"]
        ]) as? [URL])?.first
        guard board.availableType(from: types) != nil || file != nil else { return false }
        guard composerImage == nil, board.pasteboardItems?.count == 1 else {
            flashStatus("One image per card — submit or remove it first")
            return true
        }
        let data = board.availableType(from: types).flatMap { board.data(forType: $0) }
            ?? file.flatMap { try? Data(contentsOf: $0) }
        guard let data, let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]),
              let preview = NSImage(data: png) else {
            flashStatus("Couldn't read image")
            return true
        }
        var text = composerText
        // Eaty's rich copy includes a plain-text caption. Finder also supplies
        // text for file URLs, but that text is a path, not a caption.
        if board.availableType(from: [.fileURL]) == nil,
           board.availableType(from: [.rtfd]) != nil,
           let caption = board.string(forType: .string),
           !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += caption
        }
        changeAttachment((png, preview), text: text)
        return true
    }

    func removeComposerImage() {
        guard composerImage != nil else { return }
        changeAttachment(nil, text: composerText)
    }

    private func changeAttachment(_ image: ComposerImage?, text: String) {
        let previous = composerImage
        let previousText = composerText
        composerUndoManager.registerUndo(withTarget: self) { store in
            store.changeAttachment(previous, text: previousText)
        }
        composerImage = image
        composerText = text
    }

    @discardableResult
    func submitComposer() -> Bool {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard composerImage != nil || !trimmed.isEmpty else { return false }
        let saved: StashNote?
        if let composerImage {
            saved = appendScreenshot(pngData: composerImage.png, caption: trimmed)
        } else {
            saved = appendNote(content: trimmed, sourceApp: nil)
        }
        guard saved != nil else {
            flashStatus("Failed to save note")
            return false
        }
        composerUndoManager.removeAllActions()
        composerImage = nil
        composerText = ""
        return true
    }

    @discardableResult
    func appendNote(content: String, imagePath: String? = nil, sourceApp: String?) -> StashNote? {
        let note = StashNote(content: content, imagePath: imagePath, sourceApp: sourceApp)
        document.notes.append(note)
        guard save(action: imagePath == nil ? "Added to Eaty" : "Captured screenshot") else {
            document.notes.removeAll { $0.id == note.id }
            return nil
        }
        return note
    }

    @discardableResult
    func appendScreenshot(pngData: Data, caption: String, sourceApp: String? = nil) -> StashNote? {
        guard !isStorageCorrupted else {
            flashStatus("Storage locked — original files preserved")
            return nil
        }
        let filename = Self.makeShotFilename()
        let url = shotsDirectory.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: shotsDirectory, withIntermediateDirectories: true)
            try pngData.write(to: url, options: .atomic)
        } catch {
            return nil
        }

        guard let note = appendNote(content: caption, imagePath: filename, sourceApp: sourceApp) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return note
    }

    @discardableResult
    func replaceScreenshot(noteID: UUID, pngData: Data, caption: String) -> Bool {
        guard !isStorageCorrupted else {
            flashStatus("Storage locked — original files preserved")
            return false
        }
        guard let idx = document.notes.firstIndex(where: { $0.id == noteID }) else {
            return false
        }

        let filename = Self.makeShotFilename()
        let url = shotsDirectory.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: shotsDirectory, withIntermediateDirectories: true)
            try pngData.write(to: url, options: .atomic)
        } catch {
            flashStatus("Failed to write screenshot")
            return false
        }

        let snapshot = document
        document.notes[idx].imagePath = filename
        document.notes[idx].content = caption
        document.notes[idx].updatedAt = Date()

        guard saveUndoableChange(from: snapshot, action: "Updated screenshot") else {
            try? FileManager.default.removeItem(at: url)
            flashStatus("Failed to update note")
            return false
        }

        return true
    }

    func imageURL(for note: StashNote) -> URL? {
        guard let name = note.imagePath else { return nil }
        let url = shotsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func imageData(for note: StashNote) -> Data? {
        guard let url = imageURL(for: note) else { return nil }
        return try? Data(contentsOf: url)
    }

    func copyImageData(_ pngData: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        if let nsImg = NSImage(data: pngData), let tiff = nsImg.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        flashStatus("Copied image")
    }

    private static func makeShotFilename() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = UUID().uuidString.prefix(6).lowercased()
        return "shot-\(f.string(from: Date()))-\(suffix).png"
    }

    // MARK: - Inline editing

    var isEditing: Bool { editingNoteID != nil || editingTodoID != nil }

    var composerHasDraft: Bool {
        panelPage == .stash ? !composerText.isEmpty || composerImage != nil : !todoComposerText.isEmpty
    }

    /// An empty composer is adjacent to the last visible row. A page tab has
    /// no implicit edit target, and a draft always belongs to the text editor.
    var editTargetID: UUID? {
        guard !isPageHeaderFocused else { return nil }
        let ids = panelPage == .stash ? orderedVisibleNoteIDs : visibleTodos.map(\.id)
        if let focus = panelPage == .stash ? keyboardFocusedNoteID : keyboardFocusedTodoID {
            return ids.contains(focus) ? focus : nil
        }
        return composerHasDraft ? nil : ids.last
    }

    func beginInlineEdit() {
        guard !isEditing, preview == nil, removedNotes == nil else { return }
        guard let id = editTargetID else {
            let empty = panelPage == .stash ? visibleNotes.isEmpty : visibleTodos.isEmpty
            flashStatus(empty ? "No items to edit" : "Focus a row to edit")
            return
        }
        closeActionPalette()
        if panelPage == .stash, let note = note(for: id) {
            if keyboardFocusedNoteID != id { focusNote(id) }
            inlineEditDraft = note.content
            editingNoteID = id
        } else if panelPage == .shelf, let todo = visibleTodos.first(where: { $0.id == id }) {
            keyboardFocusedTodoID = id
            inlineEditDraft = todo.title
            editingTodoID = id
        }
    }

    func cancelInlineEdit() {
        editingNoteID = nil
        editingTodoID = nil
        inlineEditDraft = ""
    }

    @discardableResult
    func commitInlineEdit() -> Bool {
        let saved: Bool
        if let id = editingNoteID {
            saved = updateNote(id: id, content: inlineEditDraft)
        } else if let id = editingTodoID {
            saved = updateTodo(id: id, title: inlineEditDraft)
        } else {
            return false
        }
        if saved { cancelInlineEdit() }
        return saved
    }

    // MARK: - Selection

    /// The raised row is independent of the explicit checks.
    private func focusNote(_ id: UUID) {
        keyboardSelectionSteps.removeAll()
        isPageHeaderFocused = false
        keyboardFocusedTodoID = nil
        keyboardFocusedNoteID = id
        lastSelectedNoteID = id
    }

    func selectNote(_ id: UUID, additive: Bool = false, range: Bool = false) {
        guard orderedVisibleNoteIDs.contains(id) else { return }
        let anchor = lastSelectedNoteID
        focusNote(id)
        if range, let anchor {
            let all = orderedVisibleNoteIDs
            if let i1 = all.firstIndex(of: anchor), let i2 = all.firstIndex(of: id) {
                let lower = min(i1, i2)
                let upper = max(i1, i2)
                selectedNoteIDs = Set(all[lower...upper])
                lastSelectedNoteID = anchor
                return
            }
        }

        if additive {
            if selectedNoteIDs.contains(id) {
                selectedNoteIDs.remove(id)
            } else {
                selectedNoteIDs.insert(id)
            }
        } else {
            selectedNoteIDs = [id]
        }
    }

    func clearChecks() {
        selectedNoteIDs.removeAll()
        keyboardSelectionSteps.removeAll()
        lastSelectedNoteID = keyboardFocusedNoteID
    }

    func clearSelection() {
        clearChecks()
        lastSelectedNoteID = nil
        keyboardFocusedNoteID = nil
        keyboardFocusedTodoID = nil
        isPageHeaderFocused = false
    }

    func selectAllVisibleNotes() {
        guard panelPage == .stash else { return }
        let ids = orderedVisibleNoteIDs
        guard let first = ids.first else { return }
        let focus = keyboardFocusedNoteID.flatMap { ids.contains($0) ? $0 : nil } ?? first
        selectNote(focus)
        selectedNoteIDs = Set(ids)
    }

    var hasExtendedSelection: Bool {
        selectedNoteIDs.count > 1 || (selectedNoteIDs.count == 1 && selectedNoteIDs.first != keyboardFocusedNoteID)
    }

    // Deliberate list deletion advances focus. Pasting and background changes
    // use deleteNotes directly and must not select a new card.
    @discardableResult
    func deleteListSelection() -> Bool {
        let isStash = panelPage == .stash
        let order = isStash ? orderedVisibleNoteIDs : visibleTodos.map(\.id)
        let focus = isStash ? keyboardFocusedNoteID : keyboardFocusedTodoID
        let targets: Set<UUID> = isStash ? Set(actionNotes.map(\.id)) : focus.map { [$0] } ?? []
        guard !targets.isEmpty else { return false }

        let anchor = focus.flatMap { order.firstIndex(of: $0) } ?? order.startIndex
        let next = order[anchor...].first { !targets.contains($0) }
            ?? order[..<anchor].last { !targets.contains($0) }

        if isStash {
            guard deleteNotes(targets) else { return false }
        } else {
            guard let focus, deleteTodo(focus) else { return false }
        }
        clearSelection()
        if let next {
            if isStash { focusNote(next) } else { keyboardFocusedTodoID = next }
        } else {
            isPageHeaderFocused = true
        }
        return true
    }

    func toggleFocusedNoteSelection() {
        guard panelPage == .stash, let id = keyboardFocusedNoteID else { return }
        selectNote(id, additive: true)
    }

    func prepareForPanelOpening() {
        showPage(.stash, focusComposer: true)
        stashScrollToEndRequestID += 1
    }

    var hasAnyKeyboardFocus: Bool {
        keyboardFocusedNoteID != nil || keyboardFocusedTodoID != nil || isPageHeaderFocused
    }

    /// Up enters the list from the composer. Plain Down ends at the composer.
    /// Returns true when the panel, rather than the composer, should receive key events.
    func moveKeyboardFocus(
        up: Bool,
        fromComposer: Bool,
        extendingSelection: Bool = false,
        addingToSelection: Bool = false
    ) -> Bool {
        let ids = panelPage == .stash ? orderedVisibleNoteIDs : visibleTodos.map(\.id)
        let focusedID = panelPage == .stash ? keyboardFocusedNoteID : keyboardFocusedTodoID
        if fromComposer && (!up || ids.isEmpty) { return false }
        if isPageHeaderFocused && up { return true }

        let nextIndex: Int
        if fromComposer {
            nextIndex = ids.count - 1
        } else if isPageHeaderFocused {
            nextIndex = 0
        } else if let focusedID, let index = ids.firstIndex(of: focusedID) {
            nextIndex = index + (up ? -1 : 1)
            if nextIndex < 0 || (nextIndex == ids.count && (extendingSelection || addingToSelection)) {
                return true
            }
        } else {
            guard up else { return false }
            nextIndex = ids.count - 1
        }

        keyboardFocusedNoteID = nil
        keyboardFocusedTodoID = nil
        isPageHeaderFocused = false

        guard ids.indices.contains(nextIndex) else {
            keyboardSelectionSteps.removeAll()
            requestPageComposerFocus()
            return false
        }
        if panelPage == .stash && addingToSelection {
            let id = ids[nextIndex]
            if selectedNoteIDs.isEmpty, let focusedID { selectedNoteIDs.insert(focusedID) }
            if let step = keyboardSelectionSteps.last, step.to == focusedID, step.from == id {
                keyboardSelectionSteps.removeLast()
                if step.added { selectedNoteIDs.remove(step.to) }
            } else {
                if keyboardSelectionSteps.last?.to != focusedID { keyboardSelectionSteps.removeAll() }
                let added = selectedNoteIDs.insert(id).inserted
                if let focusedID {
                    keyboardSelectionSteps.append((from: focusedID, to: id, added: added))
                }
            }
            keyboardFocusedNoteID = id
            lastSelectedNoteID = id
        } else if panelPage == .stash && extendingSelection {
            selectNote(ids[nextIndex], range: true)
        } else if panelPage == .stash {
            focusNote(ids[nextIndex])
        } else {
            keyboardFocusedTodoID = ids[nextIndex]
        }
        return true
    }

    // MARK: - Card preview

    func showPreview(_ id: UUID) {
        guard panelPage == .stash, let note = visibleNotes.first(where: { $0.id == id }) else { return }
        closeActionPalette()
        let image = imageURL(for: note).flatMap { url -> NSImage? in
            guard let image = NSImage(contentsOf: url), image.isValid,
                  image.size.width > 0, image.size.height > 0 else { return nil }
            return image
        }
        preview = Preview(note: note, image: image)
    }

    func stepPreview(up: Bool) {
        let ids = orderedVisibleNoteIDs
        guard let id = previewNoteID, let index = ids.firstIndex(of: id) else { return }
        let next = index + (up ? -1 : 1)
        guard ids.indices.contains(next) else { return }
        showPreview(ids[next])
    }

    func closePreview() {
        if preview != nil { preview = nil }
    }

    func showRecentlyRemoved() {
        do {
            removedNotes = try changeHistory.recentlyRemoved(excluding: Set(document.notes.map(\.id)))
            actionPaletteIndex = 0
            isActionPaletteOpen = true
        } catch {
            flashStatus("Couldn’t load recently removed cards")
        }
    }

    @discardableResult
    func restoreRemovedNote(_ id: UUID) -> Bool {
        guard var note = removedNotes?.first(where: { $0.id == id }),
              self.note(for: id) == nil else { return false }
        guard note.imagePath == nil || imageURL(for: note) != nil else {
            closeActionPalette()
            flashStatus("Can’t restore — screenshot unavailable")
            return false
        }
        let previous = document
        note.isDone = false
        document.notes.append(note)
        closeActionPalette()
        guard saveUndoableChange(from: previous, action: "Card restored") else {
            flashStatus("Couldn’t restore card")
            return false
        }
        showPage(.stash)
        focusNote(id)
        return true
    }

    func currentActionPaletteItems(targetAppName: String?) -> [StashActionItem] {
        if let removedNotes {
            return removedNotes.map { note in
                let title = note.content.isEmpty ? note.imagePath ?? "Screenshot" : note.content
                return StashActionItem(id: note.id.uuidString, title: title,
                                       systemImage: note.imagePath == nil ? "doc.text" : "photo")
            }
        }
        let recent = StashActionItem(id: "panel.recent", title: "Recently Removed…", systemImage: "clock.arrow.circlepath")
        let notes = actionNotes
        if !notes.isEmpty {
            var items: [StashActionItem] = []
            let imageCount = notes.count(where: { $0.imagePath != nil })
            let hasText = notes.contains { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if hasText || imageCount > 0 {
                items.append(StashActionItem(id: "note.copy", title: "Copy", systemImage: "doc.on.doc"))
            }
            if Self.canNumber(notes) {
                items.append(StashActionItem(id: "note.copyList", title: "Copy as Numbered List", systemImage: "list.number"))
            }
            if let targetAppName, imageCount <= 1, hasText || imageCount == 1 {
                items.append(StashActionItem(id: "note.popInsert", title: "Insert into \(targetAppName)", systemImage: "arrow.up.left.square"))
                items.append(StashActionItem(id: "note.insertKeepOpen", title: "Insert & Keep Open", systemImage: "arrow.up.left.square"))
            }
            items.append(StashActionItem(
                id: "note.toggleDone",
                title: notes.allSatisfy(\.isDone) ? "Mark as Undone" : "Mark as Done",
                systemImage: "checkmark.circle"
            ))
            if notes.allSatisfy({ !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
               imageCount == 0 || notes.count == 1 {
                items.append(StashActionItem(
                    id: "note.moveToTodo",
                    title: imageCount == 0 ? PanelPage.shelf.moveTitle : "Copy Caption to \(PanelPage.shelf.title)",
                    systemImage: "tray.full"
                ))
            }
            if let focus = editTargetID {
                let title = notes.count == 1 && notes.first?.id == focus ? "Edit" : "Edit Focused Card"
                items.append(StashActionItem(id: "note.edit", title: title, systemImage: "pencil"))
                items.append(StashActionItem(id: "note.editWindow", title: "Edit in New Window", systemImage: "macwindow"))
            }
            if notes.count == 1, let note = notes.first {
                if note.imagePath != nil {
                    items.append(StashActionItem(id: "note.annotate", title: "Annotate…", systemImage: "pencil.tip.crop.circle"))
                }
                items.append(StashActionItem(id: "note.expand", title: expandedNoteIDs.contains(note.id) ? "Collapse" : "Expand", systemImage: "arrow.up.left.and.arrow.down.right"))
            } else if imageCount <= 1 {
                items.append(StashActionItem(id: "note.merge", title: "Merge Notes", systemImage: "arrow.triangle.merge"))
            }
            items.append(recent)
            items.append(StashActionItem(id: "note.delete", title: "Delete", systemImage: "trash", isDestructive: true))
            return items
        }

        // 2. Focused Todo item
        if let todoID = keyboardFocusedTodoID,
           let todo = document.todos.first(where: { $0.id == todoID }) {
            return [
                StashActionItem(
                    id: "todo.toggleDone",
                    title: todo.isDone ? "Mark as Undone" : "Mark as Done",
                    systemImage: "checkmark.circle"
                ),
                StashActionItem(id: "todo.moveToStash", title: PanelPage.stash.moveTitle, systemImage: "tray.and.arrow.down"),
                StashActionItem(id: "todo.copy", title: "Copy", systemImage: "doc.on.doc"),
                StashActionItem(id: "todo.edit", title: "Edit", systemImage: "pencil"),
                StashActionItem(id: "todo.delete", title: "Delete", systemImage: "trash", isDestructive: true)
            ]
        }

        // 3. Panel-level actions (when focused in a composer or page header)
        var items: [StashActionItem] = [
            StashActionItem(
                id: "panel.toggleTodo",
                title: "Open \(panelPage.other.title)",
                systemImage: "tray.full"
            ),
            StashActionItem(id: "panel.newTodo", title: "Add to \(PanelPage.shelf.title)", systemImage: "plus.circle")
        ]
        if panelPage == .stash { items.insert(recent, at: 0) }
        if completedTodoCount > 0 {
            items.append(StashActionItem(id: "panel.clearDoneTodos", title: "Clear Completed in \(PanelPage.shelf.title)", systemImage: "trash.slash"))
        }
        if editTargetID != nil {
            items.append(StashActionItem(id: panelPage == .stash ? "note.edit" : "todo.edit",
                                         title: "Edit Last Item", systemImage: "pencil"))
        }
        items.append(StashActionItem(id: "panel.copyAllMarkdown", title: "Copy All as Markdown", systemImage: "doc.text"))
        items.append(StashActionItem(id: "panel.revealFiles", title: "Reveal Local Files in Finder", systemImage: "folder"))
        items.append(StashActionItem(id: "panel.settings", title: "Settings…", systemImage: "gearshape"))
        return items
    }

    var actionPaletteHeaderTitle: String {
        if let removedNotes { return removedNotes.isEmpty ? "No recently removed cards" : "Recently Removed · ↩ Restore" }
        if panelPage == .stash {
            let count = selectedNotesInOrder().count
            if count > 0 { return count == 1 ? "Selected Item" : "\(count) Selected" }
            if keyboardFocusedNoteID != nil { return "Focused Card" }
        }
        if keyboardFocusedTodoID != nil {
            return "Item Actions"
        }
        return "Actions"
    }

    func toggleActionPalette(fromComposer: Bool = false) {
        if isActionPaletteOpen {
            cancelActionPalette()
        } else {
            paletteFromComposer = fromComposer
            actionPaletteIndex = 0
            isActionPaletteOpen = true
        }
    }

    func cancelActionPalette() {
        if paletteFromComposer { requestPageComposerFocus() }
        closeActionPalette()
    }

    func closeActionPalette() {
        paletteFromComposer = false
        isActionPaletteOpen = false
        removedNotes = nil
        actionPaletteIndex = 0
    }

    // MARK: - Note Operations

    func note(for id: UUID) -> StashNote? {
        document.notes.first(where: { $0.id == id })
    }

    var selectionNumbers: [UUID: Int] {
        guard selectedNoteIDs.count > 1 else { return [:] }
        let notes = selectedNotesInOrder()
        guard notes.count > 1 else { return [:] }
        return Dictionary(notes.enumerated().map { ($0.element.id, $0.offset + 1) }, uniquingKeysWith: min)
    }

    func selectedNotesInOrder() -> [StashNote] {
        visibleNotes.filter { selectedNoteIDs.contains($0.id) }
    }

    /// Copy, delete and insert use explicit checks first. Never substitute an
    /// unrelated focused row if checked rows became hidden or unavailable.
    var actionNotes: [StashNote] {
        guard panelPage == .stash else { return [] }
        if !selectedNoteIDs.isEmpty { return selectedNotesInOrder() }
        return visibleNotes.filter { $0.id == keyboardFocusedNoteID }
    }

    private static func canNumber(_ notes: [StashNote]) -> Bool {
        notes.count > 1 && notes.allSatisfy {
            $0.imagePath == nil && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func numberedText(_ notes: [StashNote]) -> String {
        notes.enumerated().map { "\($0.offset + 1). \($0.element.content)" }.joined(separator: "\n")
    }

    enum ReturnTarget {
        case numbered([StashNote])
        case single(UUID)
    }

    var returnTarget: ReturnTarget? {
        let notes = actionNotes
        if notes.count == 1, let note = notes.first { return .single(note.id) }
        if Self.canNumber(notes) { return .numbered(notes) }
        // A mixed selection keeps the original one-card insert behavior.
        guard let focus = keyboardFocusedNoteID, notes.contains(where: { $0.id == focus }) else { return nil }
        return .single(focus)
    }

    struct InsertPayload {
        let text: String
        let imageData: Data?
        let notes: [StashNote]
        var ids: Set<UUID> { Set(notes.map(\.id)) }
    }

    /// The external app may take time to accept the paste. Never consume an
    /// edit made while waiting, even when it kept the same card identifier.
    func unchangedIDs(afterSending payload: InsertPayload) -> Set<UUID> {
        let sent = Set(payload.notes)
        return Set(document.notes.compactMap { note in
            guard sent.contains(note), note.id != editingNoteID else { return nil }
            if note.imagePath != nil, imageData(for: note) != payload.imageData { return nil }
            return note.id
        })
    }

    func payloadForReturn() -> InsertPayload? {
        switch returnTarget {
        case .numbered(let notes):
            return InsertPayload(text: Self.numberedText(notes), imageData: nil, notes: notes)
        case .single(let id):
            return payloadForInsert(noteID: id)
        case nil:
            flashStatus("Focus a selected card to paste")
            return nil
        }
    }

    func payloadForInsert(noteID: UUID? = nil) -> InsertPayload? {
        let notes = noteID.map { id in visibleNotes.filter { $0.id == id } } ?? actionNotes
        guard !notes.isEmpty else { return nil }
        let imageNotes = notes.filter { $0.imagePath != nil }
        if imageNotes.count > 1 {
            flashStatus("Insert one screenshot at a time")
            return nil
        }
        let text = notes
            .map(\.content)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
        let imgData = imageNotes.first.flatMap { imageData(for: $0) }
        guard imageNotes.isEmpty || imgData != nil else {
            flashStatus("Screenshot unavailable — cards kept")
            return nil
        }
        return InsertPayload(text: text, imageData: imgData, notes: notes)
    }

    func copyNotes(asList: Bool, to pasteboard: NSPasteboard = .general) {
        let notes = actionNotes
        guard !asList || Self.canNumber(notes) else { return }
        let output = asList ? Self.numberedText(notes) : notes.map(\.content)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
        let item = NSPasteboardItem()
        if !output.isEmpty { item.setString(output, forType: .string) }

        let imageNotes = notes.filter { $0.imagePath != nil }
        if !asList && !imageNotes.isEmpty {
            let richText = NSMutableAttributedString(string: "")
            var images: [Data] = []
            for note in notes {
                let hasText = !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard hasText || note.imagePath != nil else { continue }
                if richText.length > 0 { richText.append(NSAttributedString(string: "\n\n")) }
                if hasText { richText.append(NSAttributedString(string: note.content)) }
                if note.imagePath != nil {
                    guard let image = imageData(for: note) else {
                        flashStatus("Screenshot unavailable — cards kept")
                        return
                    }
                    images.append(image)
                    if hasText { richText.append(NSAttributedString(string: "\n")) }
                    let file = FileWrapper(regularFileWithContents: image)
                    file.preferredFilename = "Screenshot-\(images.count).png"
                    richText.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: file)))
                }
            }
            guard let rtfd = richText.rtfd(from: NSRange(location: 0, length: richText.length)) else {
                flashStatus("Couldn't copy cards")
                return
            }
            item.setData(rtfd, forType: .rtfd)
            if images.count == 1 { item.setData(images[0], forType: .png) }
        }
        guard !item.types.isEmpty else { return }
        pasteboard.clearContents()
        let copied = pasteboard.writeObjects([item])
        if copied { copyFeedbackID += 1 }
        flashStatus(copied ? "Copied" : "Couldn't copy cards")
    }

    func toggleDone(ids: Set<UUID>) {
        let matching = document.notes.filter { ids.contains($0.id) }
        guard !matching.isEmpty else { return }
        let snapshot = document
        let newValue = matching.contains { !$0.isDone }

        for idx in document.notes.indices where ids.contains(document.notes[idx].id) {
            document.notes[idx].isDone = newValue
            document.notes[idx].updatedAt = Date()
        }

        let action = newValue ? "Completed" : "Marked as undone"
        guard saveUndoableChange(from: snapshot, action: action) else {
            flashStatus("Failed to update note")
            return
        }

        actionFeedbackID += 1
        if newValue && !showCompleted {
            for note in document.notes where ids.contains(note.id) {
                completingNotes[note.id] = note.updatedAt
            }
            selectedNoteIDs.subtract(ids)
            if let id = keyboardFocusedNoteID, ids.contains(id) { keyboardFocusedNoteID = nil }
        }
    }

    @discardableResult
    func updateNote(id: UUID, content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = document.notes.firstIndex(where: { $0.id == id }) else { return false }
        if trimmed.isEmpty && document.notes[idx].imagePath == nil {
            return deleteNotes([id])
        }
        guard document.notes[idx].content != trimmed else { return true }
        let snapshot = document
        document.notes[idx].content = trimmed
        document.notes[idx].updatedAt = Date()
        guard saveUndoableChange(from: snapshot, action: "Edited note") else {
            flashStatus("Failed to save edit")
            return false
        }
        return true
    }

    func mergeNotes() {
        let notes = selectedNotesInOrder()
        guard notes.count >= 2 else { return }

        let imagePaths = notes.compactMap(\.imagePath)
        if imagePaths.count > 1 {
            flashStatus("Cannot merge multiple screenshots")
            return
        }

        let mergedContent = notes
            .map(\.content)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
        let keepID = notes[0].id
        let removeIDs = Set(notes.dropFirst().map(\.id))
        let survivingImagePath = imagePaths.first

        let snapshot = document
        if let keepIdx = document.notes.firstIndex(where: { $0.id == keepID }) {
            document.notes[keepIdx].content = mergedContent
            document.notes[keepIdx].imagePath = survivingImagePath
            document.notes[keepIdx].updatedAt = Date()
        }
        document.notes.removeAll { removeIDs.contains($0.id) }

        guard saveUndoableChange(from: snapshot, action: "Merged \(notes.count) notes") else {
            flashStatus("Failed to merge notes")
            return
        }

        clearChecks()
        focusNote(keepID)
        expandedNoteIDs.insert(keepID)
    }

    @discardableResult
    func deleteNotes(_ ids: Set<UUID>, action: String = "Deleted") -> Bool {
        guard document.notes.contains(where: { ids.contains($0.id) }) else { return false }
        let snapshot = document

        document.notes.removeAll { ids.contains($0.id) }
        guard saveUndoableChange(from: snapshot, action: action) else {
            flashStatus("Failed to delete note")
            return false
        }

        selectedNoteIDs.subtract(ids)
        expandedNoteIDs.subtract(ids)
        if let focused = keyboardFocusedNoteID, ids.contains(focused) {
            keyboardFocusedNoteID = nil
        }
        if let editing = editingNoteID, ids.contains(editing) {
            editingNoteID = nil
        }
        return true
    }

    @discardableResult
    func clearCompleted() -> Bool {
        deleteNotes(Set(document.notes.filter(\.isDone).map(\.id)), action: "Cleared completed")
    }

    func toggleExpand(_ id: UUID) {
        if expandedNoteIDs.contains(id) {
            expandedNoteIDs.remove(id)
        } else {
            expandedNoteIDs.insert(id)
        }
    }

    func copyAllAsMarkdown() {
        let md = MarkdownHelper.exportMarkdown(document: document)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        flashStatus("Copied Markdown")
    }

    func openStorageFolder() {
        let target = FileManager.default.fileExists(atPath: jsonFileURL.path) ? jsonFileURL : markdownFileURL
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    // MARK: - Undo

    @discardableResult
    func undoLastChange() -> Bool {
        guard let entry = undoHistory.last else { return false }
        let current = document

        // Captures and newly composed cards append outside the undo history.
        // Preserve anything appended after this action.
        let knownNotes = Set(entry.after.notes.map(\.id))
        let knownTodos = Set(entry.after.todos.map(\.id))
        document.notes = entry.before.notes + current.notes.filter { !knownNotes.contains($0.id) }
        document.todos = entry.before.todos + current.todos.filter { !knownTodos.contains($0.id) }
        guard save(action: "Undo") else {
            document = current
            flashStatus("Couldn’t undo")
            return false
        }

        undoHistory.removeLast()
        let noteIDs = Set(visibleNotes.map(\.id))
        selectedNoteIDs.formIntersection(noteIDs)
        expandedNoteIDs.formIntersection(document.notes.map(\.id))
        if let id = keyboardFocusedNoteID, !noteIDs.contains(id) {
            keyboardFocusedNoteID = nil
        }
        if let id = keyboardFocusedTodoID, !document.todos.contains(where: { $0.id == id }) {
            keyboardFocusedTodoID = nil
        }
        actionFeedbackID += 1
        flashStatus("Undone")
        return true
    }

    private func saveUndoableChange(from previous: StashDocument, action: String) -> Bool {
        guard save(action: action) else {
            document = previous
            return false
        }
        undoHistory.append(UndoEntry(before: previous, after: document))
        if undoHistory.count > Self.undoLimit {
            undoHistory.removeFirst()
        }
        flashStatus("\(action) · ⌘Z")
        return true
    }

    // MARK: - Persistence & Status

    private func save(action: String) -> Bool {
        guard !isStorageCorrupted else {
            flashStatus("Storage locked — original files preserved")
            return false
        }
        do {
            storageRevision = try changeHistory.save(document, expecting: storageRevision, action: action)
        } catch {
            return false
        }
        writeExports()
        return true
    }

    private func writeExports() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let json = try? encoder.encode(document) {
            try? json.write(to: jsonFileURL, options: .atomic)
        }
        let markdown = MarkdownHelper.exportMarkdown(document: document)
        try? markdown.write(to: markdownFileURL, atomically: true, encoding: .utf8)
    }

    func flashStatus(_ message: String) {
        statusBanner = message
        bannerTask?.cancel()
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self.statusBanner = nil
        }
    }
}
