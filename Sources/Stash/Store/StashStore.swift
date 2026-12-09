import AppKit
import Foundation
import Observation

struct StashActionItem: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    var isDestructive: Bool = false
    var shortcutHint: String? = nil
}

@MainActor
@Observable
final class StashStore {
    var document: StashDocument
    var selectedNoteIDs: Set<UUID> = []
    var lastSelectedNoteID: UUID?
    var keyboardFocusedNoteID: UUID?
    var keyboardFocusedTodoID: UUID?
    var isTodoHeaderFocused: Bool = false
    var expandedNoteIDs: Set<UUID> = []
    var editingNoteID: UUID?

    // Contextual Cmd+K Action Palette
    var isActionPaletteOpen: Bool = false
    var actionPaletteIndex: Int = 0
    var showCompleted: Bool = false
    var alwaysOnTop: Bool = true
    var clearInputAfterStash: Bool {
        didSet { UserDefaults.standard.set(clearInputAfterStash, forKey: "stash.clearInputAfterStash") }
    }
    var composerText: String = ""
    var composerFocusRequestID: Int = 0

    // Longer-term Todo drawer (collapsed by default at top of panel; toggled via click or Cmd+K)
    var isTodoExpanded: Bool = false
    var todoComposerText: String = ""
    var todoFocusRequestID: Int = 0
    var editingTodoID: UUID?

    var statusBanner: String?
    private(set) var isStorageCorrupted: Bool = false
    private(set) var storageErrorMessage: String?

    let storageDirectory: URL
    let shotsDirectory: URL
    let jsonFileURL: URL
    let markdownFileURL: URL

    private struct UndoEntry {
        let before: StashDocument
        let after: StashDocument
    }

    private static let undoLimit = 20
    private var undoHistory: [UndoEntry] = []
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

        let defaults = UserDefaults.standard
        self.clearInputAfterStash = defaults.object(forKey: "stash.clearInputAfterStash") as? Bool ?? true

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: shotsDirectory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: jsonFileURL.path) {
            do {
                let data = try Data(contentsOf: jsonFileURL)
                let loaded = try JSONDecoder().decode(StashDocument.self, from: data)
                self.document = loaded
                cleanupOrphanedShots()
            } catch {
                // Never destructively overwrite an existing corrupt/unreadable stash.json or stash.md
                self.document = StashDocument()
                self.isStorageCorrupted = true
                self.storageErrorMessage = error.localizedDescription
                self.statusBanner = "Storage error — original files preserved"
            }
        } else {
            self.document = StashDocument()
            _ = save()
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

    var pendingTodoCount: Int {
        document.todos.filter { !$0.isDone }.count
    }

    var completedTodoCount: Int {
        document.todos.filter(\.isDone).count
    }

    func toggleTodoExpanded(focusInputWhenOpening: Bool = false) {
        isTodoExpanded.toggle()
        keyboardFocusedNoteID = nil
        keyboardFocusedTodoID = nil
        isTodoHeaderFocused = !focusInputWhenOpening
        if !isTodoExpanded {
            editingTodoID = nil
        }
        guard focusInputWhenOpening else { return }
        if isTodoExpanded {
            todoFocusRequestID += 1
        } else {
            composerFocusRequestID += 1
        }
    }

    @discardableResult
    func submitTodoComposer() -> Bool {
        let trimmed = todoComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard addTodo(title: trimmed) != nil else {
            flashStatus("Failed to save shelf item")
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
        guard save() else {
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
            flashStatus("Failed to update shelf item")
            return
        }
    }

    func updateTodo(id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = document.todos.firstIndex(where: { $0.id == id }) else { return }
        if trimmed.isEmpty {
            _ = deleteTodo(id)
            return
        }
        guard document.todos[idx].title != trimmed else { return }
        let snapshot = document
        document.todos[idx].title = trimmed
        document.todos[idx].updatedAt = Date()
        guard saveUndoableChange(from: snapshot, action: "Edited Shelf item") else {
            flashStatus("Failed to save shelf item")
            return
        }
    }

    @discardableResult
    func deleteTodo(_ id: UUID) -> Bool {
        guard document.todos.contains(where: { $0.id == id }) else { return false }
        let snapshot = document
        document.todos.removeAll { $0.id == id }
        guard saveUndoableChange(from: snapshot, action: "Deleted") else {
            flashStatus("Failed to delete shelf item")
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
        guard saveUndoableChange(from: snapshot, action: "Cleared done on Shelf") else {
            flashStatus("Failed to clear shelf")
            return false
        }
        return true
    }

    /// Moves a short-term text note up into the longer-term Todo layer.
    /// If the note has a screenshot, copies its caption to Todo without deleting the screenshot.
    @discardableResult
    func moveNoteToTodo(_ noteID: UUID) -> Bool {
        guard let note = note(for: noteID) else { return false }
        let title = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            flashStatus("Image-only note cannot move to Shelf")
            return false
        }

        let snapshot = document
        let newTodo = StashTodo(title: title, isDone: note.isDone)
        document.todos.append(newTodo)

        if note.imagePath == nil {
            document.notes.removeAll { $0.id == noteID }
        }

        let action = note.imagePath == nil ? "Moved to Shelf" : "Copied caption to Shelf"
        guard saveUndoableChange(from: snapshot, action: action) else {
            flashStatus("Failed to move to Shelf")
            return false
        }

        if note.imagePath == nil {
            selectedNoteIDs.remove(noteID)
            expandedNoteIDs.remove(noteID)
            if keyboardFocusedNoteID == noteID { keyboardFocusedNoteID = nil }
        }
        return true
    }

    /// Promotes a longer-term Todo down into the active short-term Stash queue.
    @discardableResult
    func moveTodoToStash(_ todoID: UUID) -> Bool {
        guard let todo = document.todos.first(where: { $0.id == todoID }) else { return false }
        let snapshot = document

        document.todos.removeAll { $0.id == todoID }
        document.notes.append(StashNote(content: todo.title, isDone: false, sourceApp: "Shelf"))

        guard saveUndoableChange(from: snapshot, action: "Moved to Stash") else {
            flashStatus("Failed to move to Stash")
            return false
        }
        if editingTodoID == todoID { editingTodoID = nil }
        if keyboardFocusedTodoID == todoID { keyboardFocusedTodoID = nil }
        return true
    }

    // MARK: - Composer & Capture

    @discardableResult
    func submitComposer() -> Bool {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard appendNote(content: trimmed, sourceApp: nil) != nil else {
            flashStatus("Failed to save note")
            return false
        }
        composerText = ""
        return true
    }

    @discardableResult
    func appendNote(content: String, imagePath: String? = nil, sourceApp: String?) -> StashNote? {
        let note = StashNote(content: content, imagePath: imagePath, sourceApp: sourceApp)
        document.notes.append(note)
        guard save() else {
            document.notes.removeAll { $0.id == note.id }
            return nil
        }
        return note
    }

    @discardableResult
    func appendScreenshot(pngData: Data, caption: String, sourceApp: String? = nil) -> StashNote? {
        guard !isStorageCorrupted else {
            flashStatus("Storage locked — recover stash.json")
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
            flashStatus("Storage locked — recover stash.json")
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

    // MARK: - Selection

    func selectNote(_ id: UUID, additive: Bool = false, range: Bool = false) {
        if range, let anchor = lastSelectedNoteID {
            let all = orderedVisibleNoteIDs
            if let i1 = all.firstIndex(of: anchor), let i2 = all.firstIndex(of: id) {
                let lower = min(i1, i2)
                let upper = max(i1, i2)
                selectedNoteIDs = Set(all[lower...upper])
                return
            }
        }

        if additive {
            if selectedNoteIDs.contains(id) {
                selectedNoteIDs.remove(id)
            } else {
                selectedNoteIDs.insert(id)
            }
            lastSelectedNoteID = id
        } else {
            selectedNoteIDs = [id]
            lastSelectedNoteID = id
        }
    }

    func clearSelection() {
        selectedNoteIDs.removeAll()
        lastSelectedNoteID = nil
        keyboardFocusedNoteID = nil
        keyboardFocusedTodoID = nil
        isTodoHeaderFocused = false
    }

    func resetFocusToComposer() {
        keyboardFocusedNoteID = nil
        keyboardFocusedTodoID = nil
        isTodoHeaderFocused = false
        editingNoteID = nil
        editingTodoID = nil
        isActionPaletteOpen = false
        actionPaletteIndex = 0
        composerFocusRequestID += 1
    }

    var hasAnyKeyboardFocus: Bool {
        keyboardFocusedNoteID != nil || keyboardFocusedTodoID != nil || isTodoHeaderFocused
    }

    enum KeyboardFocusZone {
        case listItem
        case shelfInput
        case stashComposer
    }

    /// Spatial upward navigation:
    /// Bottom Stash Composer -> Stash cards (bottom..top) -> Shelf input (if expanded) -> Shelf items (bottom..top) -> Shelf header.
    func moveKeyboardFocusUp(from origin: KeyboardFocusZone) -> KeyboardFocusZone {
        let notes = visibleNotes
        let todos = isTodoExpanded ? visibleTodos : []

        if origin == .shelfInput {
            keyboardFocusedNoteID = nil
            if let lastTodo = todos.last {
                keyboardFocusedTodoID = lastTodo.id
                isTodoHeaderFocused = false
            } else {
                keyboardFocusedTodoID = nil
                isTodoHeaderFocused = true
            }
            return .listItem
        }

        if origin == .stashComposer {
            keyboardFocusedTodoID = nil
            isTodoHeaderFocused = false
            if let lastNote = notes.last {
                keyboardFocusedNoteID = lastNote.id
                return .listItem
            }
            if isTodoExpanded {
                keyboardFocusedNoteID = nil
                todoFocusRequestID += 1
                return .shelfInput
            }
            isTodoHeaderFocused = true
            return .listItem
        }

        // origin == .listItem
        if isTodoHeaderFocused {
            return .listItem
        }

        if let todoID = keyboardFocusedTodoID,
           let idx = todos.firstIndex(where: { $0.id == todoID }) {
            if idx > 0 {
                keyboardFocusedTodoID = todos[idx - 1].id
            } else {
                keyboardFocusedTodoID = nil
                isTodoHeaderFocused = true
            }
            return .listItem
        }

        if let noteID = keyboardFocusedNoteID,
           let idx = notes.firstIndex(where: { $0.id == noteID }) {
            if idx > 0 {
                keyboardFocusedNoteID = notes[idx - 1].id
                return .listItem
            }
            keyboardFocusedNoteID = nil
            if isTodoExpanded {
                todoFocusRequestID += 1
                return .shelfInput
            }
            isTodoHeaderFocused = true
            return .listItem
        }

        // Fallback when nothing is highlighted
        if let lastNote = notes.last {
            keyboardFocusedNoteID = lastNote.id
            return .listItem
        }
        if isTodoExpanded {
            todoFocusRequestID += 1
            return .shelfInput
        }
        isTodoHeaderFocused = true
        return .listItem
    }

    /// Spatial downward navigation:
    /// Shelf header -> Shelf items (top..bottom) -> Shelf input (if expanded) -> Stash cards (top..bottom) -> Bottom Stash Composer.
    func moveKeyboardFocusDown(from origin: KeyboardFocusZone) -> KeyboardFocusZone {
        let notes = visibleNotes
        let todos = isTodoExpanded ? visibleTodos : []

        if origin == .shelfInput {
            keyboardFocusedTodoID = nil
            isTodoHeaderFocused = false
            if let firstNote = notes.first {
                keyboardFocusedNoteID = firstNote.id
                return .listItem
            }
            keyboardFocusedNoteID = nil
            composerFocusRequestID += 1
            return .stashComposer
        }

        if origin == .stashComposer {
            if let firstNote = notes.first {
                keyboardFocusedNoteID = firstNote.id
                return .listItem
            }
            if isTodoExpanded {
                if let firstTodo = todos.first {
                    keyboardFocusedTodoID = firstTodo.id
                    return .listItem
                }
                todoFocusRequestID += 1
                return .shelfInput
            }
            isTodoHeaderFocused = true
            return .listItem
        }

        // origin == .listItem
        if isTodoHeaderFocused {
            isTodoHeaderFocused = false
            if isTodoExpanded {
                if let firstTodo = todos.first {
                    keyboardFocusedTodoID = firstTodo.id
                    return .listItem
                }
                todoFocusRequestID += 1
                return .shelfInput
            }
            if let firstNote = notes.first {
                keyboardFocusedNoteID = firstNote.id
                return .listItem
            }
            composerFocusRequestID += 1
            return .stashComposer
        }

        if let todoID = keyboardFocusedTodoID,
           let idx = todos.firstIndex(where: { $0.id == todoID }) {
            if idx < todos.count - 1 {
                keyboardFocusedTodoID = todos[idx + 1].id
                return .listItem
            }
            keyboardFocusedTodoID = nil
            todoFocusRequestID += 1
            return .shelfInput
        }

        if let noteID = keyboardFocusedNoteID,
           let idx = notes.firstIndex(where: { $0.id == noteID }) {
            if idx < notes.count - 1 {
                keyboardFocusedNoteID = notes[idx + 1].id
                return .listItem
            }
            keyboardFocusedNoteID = nil
            composerFocusRequestID += 1
            return .stashComposer
        }

        // Starting from Search: jump to first visible Stash note (or Shelf item / input)
        if let firstNote = notes.first {
            keyboardFocusedNoteID = firstNote.id
            return .listItem
        }
        if isTodoExpanded {
            if let firstTodo = todos.first {
                keyboardFocusedTodoID = firstTodo.id
                return .listItem
            }
            todoFocusRequestID += 1
            return .shelfInput
        }
        return .listItem
    }

    // MARK: - Contextual Cmd+K Action Palette

    func currentActionPaletteItems(targetAppName: String) -> [StashActionItem] {
        // 1. Focused Stash note (or single selected note)
        let activeNoteID: UUID? = keyboardFocusedNoteID
            ?? (selectedNoteIDs.count == 1 ? selectedNoteIDs.first : nil)
        if let noteID = activeNoteID, let note = note(for: noteID) {
            var items: [StashActionItem] = [
                StashActionItem(id: "note.popInsert", title: "Pop & Insert into \(targetAppName)", systemImage: "arrow.up.left.square", shortcutHint: "↵"),
                StashActionItem(id: "note.copy", title: "Copy", systemImage: "doc.on.doc")
            ]
            if note.imagePath != nil {
                items.append(StashActionItem(id: "note.copyImage", title: "Copy Image", systemImage: "photo"))
                items.append(StashActionItem(id: "note.annotate", title: "Annotate…", systemImage: "pencil.tip.crop.circle"))
            }
            items.append(StashActionItem(id: "note.edit", title: "Edit", systemImage: "pencil"))
            items.append(StashActionItem(id: "note.editWindow", title: "Edit in New Window", systemImage: "macwindow"))
            if !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(StashActionItem(id: "note.moveToTodo", title: "Move to Shelf", systemImage: "tray.full"))
            }
            items.append(StashActionItem(
                id: "note.toggleDone",
                title: note.isDone ? "Mark as Undone" : "Mark as Done",
                systemImage: "checkmark.circle"
            ))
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
                    systemImage: "checkmark.circle",
                    shortcutHint: "↵"
                ),
                StashActionItem(id: "todo.moveToStash", title: "Move to Stash", systemImage: "tray.and.arrow.down"),
                StashActionItem(id: "todo.copy", title: "Copy", systemImage: "doc.on.doc"),
                StashActionItem(id: "todo.edit", title: "Edit", systemImage: "pencil"),
                StashActionItem(id: "todo.delete", title: "Delete", systemImage: "trash", isDestructive: true)
            ]
        }

        // 3. Panel-level actions (when focused in Composer, Shelf header, or Search)
        var items: [StashActionItem] = [
            StashActionItem(
                id: "panel.toggleTodo",
                title: isTodoExpanded ? "Collapse Shelf" : "Expand Shelf",
                systemImage: "tray.full",
                shortcutHint: "↵"
            ),
            StashActionItem(id: "panel.newTodo", title: "Add to Shelf", systemImage: "plus.circle")
        ]
        if completedTodoCount > 0 {
            items.append(StashActionItem(id: "panel.clearDoneTodos", title: "Clear Done on Shelf", systemImage: "trash.slash"))
        }
        items.append(StashActionItem(id: "panel.copyAllMarkdown", title: "Copy All as Markdown", systemImage: "doc.text"))
        items.append(StashActionItem(id: "panel.revealFiles", title: "Reveal Local Files in Finder", systemImage: "folder"))
        return items
    }

    var actionPaletteHeaderTitle: String {
        if keyboardFocusedNoteID != nil || selectedNoteIDs.count == 1 {
            return "Stash Actions"
        }
        if keyboardFocusedTodoID != nil {
            return "Shelf Actions"
        }
        return "Actions"
    }

    func toggleActionPalette() {
        if isActionPaletteOpen {
            isActionPaletteOpen = false
        } else {
            actionPaletteIndex = 0
            isActionPaletteOpen = true
        }
    }

    func closeActionPalette() {
        isActionPaletteOpen = false
        actionPaletteIndex = 0
    }

    // MARK: - Note Operations

    func note(for id: UUID) -> StashNote? {
        document.notes.first(where: { $0.id == id })
    }

    func selectedNotesInOrder(fallbackID: UUID? = nil) -> [StashNote] {
        let visibleIDs = Set(visibleNotes.map(\.id))
        let visibleSelection = selectedNoteIDs.intersection(visibleIDs)

        let targetIDs: Set<UUID>
        if !visibleSelection.isEmpty {
            if let fallbackID, !visibleSelection.contains(fallbackID) {
                targetIDs = [fallbackID]
            } else {
                targetIDs = visibleSelection
            }
        } else if let fallbackID {
            targetIDs = [fallbackID]
        } else {
            return []
        }

        return document.notes.filter { targetIDs.contains($0.id) }
    }

    func payloadForSingleNote(_ id: UUID) -> (text: String, imageData: Data?, ids: Set<UUID>)? {
        guard let note = note(for: id) else { return nil }
        let imgData = imageData(for: note)
        return (note.content, imgData, [note.id])
    }

    func payloadForInsert(fallbackID: UUID? = nil) -> (text: String, imageData: Data?, ids: Set<UUID>)? {
        let notes = selectedNotesInOrder(fallbackID: fallbackID)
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
        return (text, imgData, Set(notes.map(\.id)))
    }

    func copyNotes(asList: Bool, fallbackID: UUID? = nil) {
        let notes = selectedNotesInOrder(fallbackID: fallbackID)
        guard !notes.isEmpty else { return }

        if notes.count == 1, let imgData = imageData(for: notes[0]), notes[0].content.isEmpty {
            copyImageData(imgData)
            return
        }

        let output: String
        if asList {
            output = notes.enumerated().map { idx, note in
                "\(idx + 1). \(note.content)"
            }.joined(separator: "\n")
        } else {
            output = notes.map(\.content).joined(separator: "\n\n")
        }

        NSPasteboard.general.clearContents()
        if notes.count == 1, let imgData = imageData(for: notes[0]) {
            NSPasteboard.general.setData(imgData, forType: .png)
            if let nsImg = NSImage(data: imgData), let tiff = nsImg.tiffRepresentation {
                NSPasteboard.general.setData(tiff, forType: .tiff)
            }
        }
        if !output.isEmpty {
            NSPasteboard.general.setString(output, forType: .string)
        }
        flashStatus(asList ? "Copied \(notes.count) as list" : "Copied")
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

        if newValue && !showCompleted {
            selectedNoteIDs.subtract(ids)
        }
    }

    func toggleSingleDone(_ id: UUID) {
        toggleDone(ids: [id])
    }

    func updateNote(id: UUID, content: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = document.notes.firstIndex(where: { $0.id == id }) else { return }
        if trimmed.isEmpty && document.notes[idx].imagePath == nil {
            _ = deleteNotes([id])
            return
        }
        guard document.notes[idx].content != trimmed else { return }
        let snapshot = document
        document.notes[idx].content = trimmed
        document.notes[idx].updatedAt = Date()
        guard saveUndoableChange(from: snapshot, action: "Edited note") else {
            flashStatus("Failed to save edit")
            return
        }
    }

    func mergeNotes(fallbackID: UUID? = nil) {
        let notes = selectedNotesInOrder(fallbackID: fallbackID)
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

        selectedNoteIDs = [keepID]
        lastSelectedNoteID = keepID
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
        guard save() else {
            document = current
            flashStatus("Couldn’t undo")
            return false
        }

        undoHistory.removeLast()
        removeUnreferencedImages(Set(current.notes.compactMap(\.imagePath)))
        let noteIDs = Set(visibleNotes.map(\.id))
        selectedNoteIDs.formIntersection(noteIDs)
        expandedNoteIDs.formIntersection(document.notes.map(\.id))
        if let id = keyboardFocusedNoteID, !noteIDs.contains(id) {
            keyboardFocusedNoteID = nil
        }
        if let id = keyboardFocusedTodoID, !document.todos.contains(where: { $0.id == id }) {
            keyboardFocusedTodoID = nil
        }
        flashStatus("Undone")
        return true
    }

    private func saveUndoableChange(from previous: StashDocument, action: String) -> Bool {
        guard save() else {
            document = previous
            return false
        }
        undoHistory.append(UndoEntry(before: previous, after: document))
        if undoHistory.count > Self.undoLimit {
            let expired = undoHistory.removeFirst()
            removeUnreferencedImages(Set(expired.before.notes.compactMap(\.imagePath)))
        }
        flashStatus("\(action) · ⌘Z")
        return true
    }

    private func removeUnreferencedImages(_ candidates: Set<String>) {
        var referenced = Set(document.notes.compactMap(\.imagePath))
        for entry in undoHistory {
            referenced.formUnion(entry.before.notes.compactMap(\.imagePath))
        }
        for name in candidates.subtracting(referenced) {
            try? FileManager.default.removeItem(at: shotsDirectory.appendingPathComponent(name))
        }
    }

    // MARK: - Persistence & Status

    /// Persists JSON as the single authoritative commit point; only updates Markdown after JSON succeeds.
    @discardableResult
    func save() -> Bool {
        guard !isStorageCorrupted else {
            flashStatus("Storage locked — recover stash.json")
            return false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let data = try encoder.encode(document)
            try data.write(to: jsonFileURL, options: .atomic)
        } catch {
            return false
        }

        let md = MarkdownHelper.exportMarkdown(document: document)
        try? md.write(to: markdownFileURL, atomically: true, encoding: .utf8)
        return true
    }

    private func cleanupOrphanedShots() {
        guard !isStorageCorrupted else { return }
        let referenced = Set(document.notes.compactMap(\.imagePath))
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: shotsDirectory.path) else {
            return
        }
        for name in files where name.hasPrefix("shot-") && name.hasSuffix(".png") && !referenced.contains(name) {
            try? FileManager.default.removeItem(at: shotsDirectory.appendingPathComponent(name))
        }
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
