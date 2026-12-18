import AppKit
import SwiftUI

@main
@MainActor
final class StashAppDelegate: NSObject, NSApplicationDelegate {
    private var store: StashStore!
    private var bridge: AccessibilityBridge!
    private var panelController: FloatingPanelController!
    private let hotkeyManager = GlobalHotkeyManager()
    private var shortcutSettingsWindow: ShortcutSettingsWindow?
    private let recorder = ScreenRecorder()
    private var quittingAfterRecording = false
    private var recordingClock: Task<Void, Never>?
    private var normalIcon: NSImage?
    private var statusItem: NSStatusItem?
    private var captureControllers: [CaptureWindowController] = []
    private var isCapturingScreen: Bool = false
    private var didPromptAccessibility: Bool = false
    private var screenObserver: NSObjectProtocol?

    static func main() {
        let app = NSApplication.shared
        let delegate = StashAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = StashStore()
        bridge = AccessibilityBridge()

        let rootView = ContentView(
            store: store,
            hotkeys: hotkeyManager,
            onRequestTypingFocus: { [weak self] in
                self?.capturePanelTarget()
                self?.panelController.focusForKeyboard()
            },
            onRequestPanelFocus: { [weak self] in
                guard let self else { return }
                self.capturePanelTarget()
                self.panelController.panel.makeFirstResponder(self.panelController.panel)
                self.panelController.focusForKeyboard()
            },
            onInsertNote: { [weak self] noteID in
                self?.insertNote(noteID)
            },
            onReviewRecording: { [weak self] note in self?.reviewRecording(note) },
            onReturn: { [weak self] in self?.insertFromReturn() },
            onExecuteActionItem: { [weak self] actionID in
                self?.executeActionPaletteItem(actionID)
            }
        )

        connectPanel(FloatingPanelController(rootView: rootView), store: store, onReturn: rootView.onReturn)
        store.onPreviewChange = { [weak self] preview in
            self?.panelController.updateImagePreview(preview)
        }
        panelController.onCancelPreview = { [weak self] in
            self?.store.closePreview()
        }
        bridge.onExternalAppActivated = { [weak self] in
            guard let self, self.panelController.panel.isVisible else { return }
            self.store.pasteTargetName = self.bridge.capturedPasteTargetName
        }
        setupStatusItem()
        setupHotkeys()

        // Prewarm ScreenCaptureKit display list & invalidate on display changes (from T3Shot)
        Task { await ScreenGrabber.prewarm() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            ScreenGrabber.screenConfigurationChanged()
            MainActor.assumeIsolated {
                self?.panelController.displayConfigurationChanged()
            }
        }

        // Optional CLI launch flags (from T3Shot, without T3 delivery)
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--permissions") {
            print("辅助功能（读选区/输入框/粘回）：\(GlobalHotkeyManager.isAccessibilityTrusted ? "已授权" : "未授权")")
            print("输入监控（全局键盘监听）：\(CGPreflightListenEventAccess() ? "已授权" : "未授权")")
            print("屏幕录制（整屏截图）：\(CGPreflightScreenCaptureAccess() ? "已授权" : "未授权")")
            exit(0)
        }
        if args.contains("--fullscreen") {
            captureFullScreenAndAnnotate()
            return
        }
        if let idx = args.firstIndex(of: "--image"), idx + 1 < args.count {
            let url = URL(fileURLWithPath: args[idx + 1])
            if let img = NSImage(contentsOf: url) {
                openAnnotateWindow(image: img, screen: ScreenGrabber.screenUnderMouse())
                return
            }
        }

        panelController.showWithoutStealingFocus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.active else { return .terminateNow }
        quittingAfterRecording = true
        recorder.stop()
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.stop()
        panelController?.stop()
        bridge?.stop()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Panel Show / Dismiss & Keyboard Navigation (Esc, ↑/↓, Enter)

    func connectPanel(_ controller: FloatingPanelController, store: StashStore, onReturn: @escaping () -> Void) {
        self.store = store
        panelController = controller
        panelController.onKeyEvent = { [weak self] event in
            self?.handlePanelKeyEvent(event, onReturn: onReturn) ?? false
        }
        panelController.onShortcutHints = { [weak self] visible in
            guard let self else { return }
            self.store.isShowingShortcutHints = visible
        }
        panelController.onPageSwipe = { [weak self] towardShelf in
            guard let self, !self.store.isActionPaletteOpen, self.store.previewNoteID == nil,
                  self.store.editingNoteID == nil, self.store.editingTodoID == nil,
                  (self.panelController.panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
            return self.changePanelPage(to: towardShelf ? .shelf : .stash)
        }
    }

    private func capturePanelTarget() {
        bridge.snapshotExternalTargetIfExternal()
        store.pasteTargetName = bridge.capturedPasteTargetName
    }

    private func showPanelWithComposerFocus() {
        capturePanelTarget()
        panelController.panel.makeFirstResponder(panelController.panel)
        store.prepareForPanelOpening()
        panelController.focusForKeyboard()
    }

    private func dismissPanelAndRestoreFocus() {
        store.showPage(.stash)
        store.clearSelection()
        panelController.hide()
        bridge.reactivateLastExternalAppIfNeeded()
    }

    private func togglePanel() {
        if panelController.panel.isVisible {
            dismissPanelAndRestoreFocus()
        } else {
            showPanelWithComposerFocus()
        }
    }

    private func executeActionPaletteItem(_ actionID: String) {
        if store.removedNotes != nil, let id = UUID(uuidString: actionID) {
            store.restoreRemovedNote(id)
            return
        }
        let notes = store.actionNotes
        let activeNoteID = notes.count == 1 ? notes.first?.id : nil
        let selectedIDs = Set(notes.map(\.id))
        let activeTodoID = store.keyboardFocusedTodoID

        withAnimation(.easeOut(duration: 0.12)) {
            store.closeActionPalette()
        }

        switch actionID {
        case "panel.recent":
            store.showRecentlyRemoved()
        case "note.popInsert":
            guard let payload = store.payloadForInsert() else { return }
            executePopAndPaste(payload: payload)
        case "note.insertKeepOpen":
            insertNotesKeepOpen()
        case "note.copy":
            store.copyNotes(asList: false)
        case "note.copyList":
            store.copyNotes(asList: true)
        case "note.annotate":
            if let noteID = activeNoteID, let note = store.note(for: noteID) {
                reannotateExistingNote(note)
            }
        case "note.edit", "todo.edit":
            if store.editTargetID != nil {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            store.beginInlineEdit()
        case "note.editWindow":
            if let noteID = store.editTargetID, let note = store.note(for: noteID) {
                if note.videoURL != nil {
                    reviewRecording(note)
                    return
                }
                bridge.snapshotExternalTargetIfExternal()
                panelController.openEditWindow(note: note) { [weak self] updated in
                    self?.store.updateNote(id: note.id, content: updated)
                }
            }
        case "note.moveToTodo":
            store.moveNotesToShelf(selectedIDs)
        case "note.toggleDone":
            store.toggleDone(ids: selectedIDs)
        case "note.expand":
            if let activeNoteID { store.toggleExpand(activeNoteID) }
        case "note.merge":
            store.mergeNotes()
        case "note.delete", "todo.delete":
            store.deleteListSelection()
        case "todo.toggleDone":
            if let todoID = activeTodoID {
                store.toggleTodoDone(todoID)
            }
        case "todo.moveToStash":
            if let todoID = activeTodoID {
                _ = store.moveTodoToStash(todoID)
            }
        case "todo.copy":
            if let todoID = activeTodoID,
               let todo = store.document.todos.first(where: { $0.id == todoID }) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(todo.title, forType: .string)
                store.flashStatus("Copied")
            }
        case "panel.toggleTodo":
            _ = changePanelPage(to: store.panelPage == .stash ? .shelf : .stash)
        case "panel.newTodo":
            store.showPage(.shelf, focusComposer: true)
        case "panel.clearDoneTodos":
            _ = store.clearCompletedTodos()
        case "panel.copyAllMarkdown":
            store.copyAllAsMarkdown()
        case "panel.settings":
            showSettingsAction()
        case "panel.revealFiles":
            store.openStorageFolder()
        default:
            break
        }
    }

    @discardableResult
    private func changePanelPage(to page: PanelPage) -> Bool {
        guard store.panelPage != page else { return false }
        panelController.panel.makeFirstResponder(panelController.panel)
        store.showPage(page)
        return true
    }

    private func handlePanelKeyEvent(_ event: NSEvent, onReturn: () -> Void) -> Bool {
        // Release the preview even if the user lets go of a required modifier first.
        if event.type == .keyUp || event.type == .flagsChanged {
            guard store.previewNoteID != nil,
                  hotkeyManager.shortcut(for: .preview)?.released(by: event) == true else { return false }
            store.closePreview()
            return event.type == .keyUp
        }

        // Never interfere with active IME composition (WeType / Apple Pinyin)
        if let tv = panelController.panel.firstResponder as? NSTextView, tv.hasMarkedText() {
            return false
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option])

        let shiftHeld = event.modifierFlags.contains(.shift)
        let plain = mods.isEmpty && !shiftHeld
        let isVerticalArrow = event.keyCode == 126 || event.keyCode == 125
        if store.previewNoteID != nil, let key = hotkeyManager.shortcut(for: .preview) {
            if mods == .command, !shiftHeld, event.charactersIgnoringModifiers?.lowercased() == "c",
               let preview = store.preview, preview.image != nil {
                if !event.isARepeat { store.copyImage(for: preview.note) }
                return true
            }
            if key.keyCode == event.keyCode { return true }
            if key.matchesModifiers(event.modifierFlags) && isVerticalArrow {
                store.stepPreview(up: event.keyCode == 126)
                return true
            }
            if event.keyCode == 53 {
                if !event.isARepeat { store.closePreview() }
                return true
            }
            if hotkeyManager.matches(event, .edit) {
                if let editor = panelController.panel.firstResponder as? NSTextView,
                   editor.selectedRange().length > 0 { return false }
                store.flashStatus("Close preview to edit the focused card")
                return true
            }
            // Let the preview handle scrolling and copying selected text.
            return false
        }

        if mods == .command, !event.modifierFlags.contains(.shift),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            if let editor = panelController.panel.firstResponder as? NSTextView {
                if editor.undoManager?.canUndo == true {
                    editor.undoManager?.undo()
                    return true
                }
                if !(editor is SubmittingTextView) { return false }
            }
            guard store.editingNoteID == nil, store.editingTodoID == nil else { return false }
            return withAnimation(.easeOut(duration: 0.15)) {
                let didUndo = store.undoLastChange()
                if didUndo { store.closeActionPalette() }
                return didUndo
            }
        }

        if mods == .command && !shiftHeld && event.charactersIgnoringModifiers == "," {
            if !event.isARepeat { showSettingsAction() }
            return true
        }

        if hotkeyManager.matches(event, .actions) {
            guard !event.isARepeat else { return true }
            if store.editingNoteID != nil || store.editingTodoID != nil {
                return false
            }
            withAnimation(.easeOut(duration: 0.12)) {
                store.toggleActionPalette(fromComposer: panelController.panel.firstResponder is SubmittingTextView)
            }
            if store.isActionPaletteOpen {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            return true
        }

        if hotkeyManager.matches(event, .edit), !store.isEditing {
            guard store.removedNotes == nil else { return false }
            if let editor = panelController.panel.firstResponder as? NSTextView {
                guard editor is SubmittingTextView else { return false }
                if !editor.string.isEmpty || store.composerHasDraft {
                    if editor.selectedRange().length == 0 {
                        store.flashStatus("Move to the list with ↑ to edit a row")
                    }
                    return false
                }
            }
            if !event.isARepeat {
                executeActionPaletteItem(store.panelPage == .stash ? "note.edit" : "todo.edit")
            }
            return true
        }

        // When Action Palette is open, capture Esc, Up, Down, Enter strictly for the palette
        if store.isActionPaletteOpen {
            let items = store.currentActionPaletteItems(targetAppName: store.pasteTargetName)
            guard mods.isEmpty else { return false }

            if event.keyCode == 53 && !shiftHeld { // Esc closes palette only
                guard !event.isARepeat else { return true }
                withAnimation(.easeOut(duration: 0.12)) {
                    store.cancelActionPalette()
                }
                return true
            }
            if event.keyCode == 126 && !shiftHeld && !items.isEmpty { // Up
                store.actionPaletteIndex = (store.actionPaletteIndex - 1 + items.count) % items.count
                return true
            }
            if event.keyCode == 125 && !shiftHeld && !items.isEmpty { // Down
                store.actionPaletteIndex = (store.actionPaletteIndex + 1) % items.count
                return true
            }
            if (event.keyCode == 36 || event.keyCode == 76) && !shiftHeld && !items.isEmpty { // Enter executes
                guard !event.isARepeat else { return true }
                let idx = min(max(store.actionPaletteIndex, 0), items.count - 1)
                executeActionPaletteItem(items[idx].id)
                return true
            }
            return true
        }

        if plain && event.keyCode == 53 {
            guard !event.isARepeat else { return true }
            if store.isEditing {
                store.cancelInlineEdit()
                panelController.panel.makeFirstResponder(panelController.panel)
            } else if !store.selectedNoteIDs.isEmpty {
                store.clearChecks()
            } else {
                dismissPanelAndRestoreFocus()
            }
            return true
        }

        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if store.isEditing {
            // Leave marked text, Shift-Return and editor shortcuts to AppKit.
            guard plain, isReturn, let editor = panelController.panel.firstResponder as? NSTextView,
                  !(editor is SubmittingTextView) else { return false }
            guard !event.isARepeat else { return true }
            // Read the live field before SwiftUI tears it down, including any
            // final characters that haven't propagated to the binding yet.
            store.inlineEditDraft = editor.string
            if store.commitInlineEdit() { panelController.panel.makeFirstResponder(panelController.panel) }
            return true
        }

        let addingToSelection = mods == .command && !shiftHeld && store.panelPage == .stash && isVerticalArrow

        if mods == .command, !shiftHeld, event.charactersIgnoringModifiers?.lowercased() == "v",
           store.panelPage == .stash, panelController.panel.firstResponder is SubmittingTextView {
            return store.pasteComposerImage(from: .general)
        }

        let inEditor = panelController.panel.firstResponder is NSTextView
        if !inEditor {
            if hotkeyManager.matches(event, .preview), let id = store.keyboardFocusedNoteID {
                if !event.isARepeat { store.showPreview(id) }
                return true
            }
            if hotkeyManager.matches(event, .delete) {
                if !event.isARepeat { store.deleteListSelection() }
                return true
            }
        }
        if hotkeyManager.matches(event, .later) || hotkeyManager.matches(event, .keep) {
            _ = changePanelPage(to: hotkeyManager.matches(event, .later) ? .stash : .shelf)
            return true
        }

        if mods == .command && !shiftHeld && !inEditor && store.panelPage == .stash {
            if isReturn, store.keyboardFocusedNoteID != nil {
                if !event.isARepeat { store.toggleFocusedNoteSelection() }
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a":
                if !event.isARepeat { store.selectAllVisibleNotes() }
                return true
            case "c" where !store.actionNotes.isEmpty:
                store.copyNotes(asList: false)
                return true
            default:
                break
            }
        }

        guard mods.isEmpty || addingToSelection else { return false }

        if event.keyCode == 48 { // Tab
            if store.isPageHeaderFocused {
                store.showPage(store.panelPage, focusComposer: true)
            } else {
                panelController.panel.makeFirstResponder(panelController.panel)
                store.showPage(store.panelPage)
            }
            return true
        }

        let composer = panelController.panel.firstResponder as? SubmittingTextView
        if !shiftHeld && (event.keyCode == 123 || event.keyCode == 124) {
            if let composer, !composer.string.isEmpty { return false }
            _ = changePanelPage(to: event.keyCode == 124 ? .shelf : .stash)
            return true
        }

        if isVerticalArrow {
            let up = event.keyCode == 126
            if shiftHeld && (store.panelPage != .stash || store.keyboardFocusedNoteID == nil) {
                return false
            }
            let fromComposer = composer != nil && !store.hasAnyKeyboardFocus
            if fromComposer, let composer {
                guard up && composer.isCaretOnFirstLine else { return false }
                if addingToSelection && !composer.string.isEmpty { return false }
            }
            if store.moveKeyboardFocus(
                up: up,
                fromComposer: fromComposer,
                extendingSelection: shiftHeld,
                addingToSelection: addingToSelection
            ) {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            return true
        }

        if isReturn && !shiftHeld {
            if store.isPageHeaderFocused {
                return true
            }
            if let todoID = store.keyboardFocusedTodoID {
                store.toggleTodoDone(todoID)
                return true
            }
            if store.panelPage == .stash, store.keyboardFocusedNoteID != nil {
                if !event.isARepeat { onReturn() }
                return true
            }
            return false
        }

        return false
    }

    // MARK: - Screenshot + Liquid Glass Annotation (Inherited from T3Shot)

    func captureFullScreenAndAnnotate() {
        guard !isCapturingScreen else { return }
        isCapturingScreen = true

        let wasPanelVisible = panelController.panel.isVisible
        if wasPanelVisible {
            panelController.hide()
        }

        Task { @MainActor in
            defer { self.isCapturingScreen = false }
            if wasPanelVisible {
                try? await Task.sleep(for: .milliseconds(70))
            }
            guard let shot = await ScreenGrabber.grabFullscreenUnderMouse() else {
                if wasPanelVisible { self.panelController.showWithoutStealingFocus() }
                self.panelController.showCapturedHUD(text: "需要屏幕录制权限")
                return
            }
            self.openAnnotateWindow(
                image: shot.image,
                screen: shot.screen,
                restorePanelOnClose: wasPanelVisible
            )
        }
    }

    func captureRegionAndAnnotate() {
        guard !isCapturingScreen else { return }
        isCapturingScreen = true

        let wasPanelVisible = panelController.panel.isVisible
        if wasPanelVisible {
            panelController.hide()
        }

        Task { @MainActor in
            defer { self.isCapturingScreen = false }
            if wasPanelVisible {
                try? await Task.sleep(for: .milliseconds(70))
            }
            guard let shot = await ScreenGrabber.grabRegionInteractive() else {
                if wasPanelVisible { self.panelController.showWithoutStealingFocus() }
                return
            }
            self.openAnnotateWindow(
                image: shot.image,
                screen: shot.screen,
                restorePanelOnClose: wasPanelVisible
            )
        }
    }

    private func reannotateExistingNote(_ note: StashNote) {
        guard let url = store.imageURL(for: note),
              let image = NSImage(contentsOf: url) else {
            return
        }
        openAnnotateWindow(
            image: image,
            initialCaption: note.content,
            replacingNoteID: note.id,
            screen: ScreenGrabber.screenUnderMouse()
        )
    }

    private func openAnnotateWindow(
        image: NSImage,
        initialCaption: String = "",
        replacingNoteID: UUID? = nil,
        screen: NSScreen?,
        restorePanelOnClose: Bool = false
    ) {
        bridge.snapshotExternalTargetIfExternal()
        let controller = CaptureWindowController(
            media: .screenshot(image),
            initialCaption: initialCaption,
            screen: screen
        )

        controller.onSaveToStash = { [weak self] pngData, caption in
            guard let self else { return false }
            if let noteID = replacingNoteID {
                let updated = self.store.replaceScreenshot(noteID: noteID, pngData: pngData, caption: caption)
                self.panelController.showCapturedHUD(text: updated ? "Updated" : "Update failed")
                return updated
            } else {
                let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
                let saved = self.store.appendScreenshot(
                    pngData: pngData,
                    caption: trimmedCaption,
                    sourceApp: self.bridge.lastExternalApp?.localizedName
                ) != nil
                self.panelController.showCapturedHUD(text: saved ? "Captured" : "Save failed",
                                                       event: saved ? .capture : .message)
                return saved
            }
        }

        controller.onCopyImage = { [weak self] pngData in
            self?.store.copyImageData(pngData)
            self?.panelController.showCapturedHUD(text: "Copied image")
        }

        showCaptureWindow(controller, restorePanelOnClose: restorePanelOnClose)
    }

    private func reviewRecording(_ note: StashNote) {
        guard let url = note.availableVideo else {
            store.flashStatus("Recording unavailable")
            return
        }
        openRecordingWindow(url: url, editing: note)
    }

    private func openRecordingWindow(url: URL, editing note: StashNote? = nil) {
        bridge.snapshotExternalTargetIfExternal()
        let controller = CaptureWindowController(media: .recording(url), initialCaption: note?.content ?? "",
                                                 screen: ScreenGrabber.screenUnderMouse())
        controller.onSaveRecording = { [weak self] url, prompt in
            guard let self else { return false }
            if let note {
                guard self.store.note(for: note.id)?.availableVideo == url,
                      self.store.updateNote(id: note.id, content: prompt) else { return false }
            } else {
                guard self.store.appendRecording(url: url, prompt: prompt) != nil else { return false }
            }
            self.panelController.showCapturedHUD(text: note == nil ? "Captured" : "Updated", event: .capture)
            return true
        }
        let restore = panelController.panel.isVisible
        if restore { panelController.hide() }
        showCaptureWindow(controller, restorePanelOnClose: restore, playRecording: note != nil)
    }

    private func showCaptureWindow(_ controller: CaptureWindowController, restorePanelOnClose: Bool,
                                   playRecording: Bool = false) {
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.captureControllers.removeAll { $0 === controller }
            if restorePanelOnClose {
                self.panelController.showWithoutStealingFocus()
            }
        }

        captureControllers.append(controller)
        controller.show(playRecording: playRecording)
    }

    // MARK: - Unified Smart Capture
    // 1) Has selection -> capture selection
    // 2) Focused in input with text -> stash draft (+ optional clear)
    // 3) No selection AND (not in input OR input is empty) -> fullscreen screenshot + annotate -> Stash composer

    private func performSmartCapture() {
        let shouldClear = store.clearInputAfterStash
        bridge.smartCapture(
            clearInputAfter: shouldClear,
            persistCaptured: { [weak self] result in
                guard let self else { return false }
                return self.store.appendNote(content: result.text, sourceApp: result.sourceApp) != nil
            }
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .captured(let result):
                switch result.kind {
                case .selection:
                    self.panelController.showCapturedHUD(text: "Captured", event: .capture)
                case .inputDraft(let cleared):
                    self.panelController.showCapturedHUD(text: cleared ? "Saved & cleared" : "Draft saved",
                                                           event: .capture)
                }
            case .saveFailed:
                self.panelController.showCapturedHUD(text: "Save failed — draft kept")
            case .triggerScreenshot:
                self.captureFullScreenAndAnnotate()
            case .missingAccessibilityPermission:
                self.panelController.showCapturedHUD(text: "请先在辅助功能中删掉旧 Eaty 后重新勾选")
                if !self.didPromptAccessibility {
                    self.didPromptAccessibility = true
                    GlobalHotkeyManager.requestAccessibilityPrompt()
                }
            }
        }
    }

    // MARK: - Pop, Paste into Original Cursor, Remove Item Only On Success

    private func insertFromReturn() {
        guard let payload = store.payloadForReturn() else { return }
        executePopAndPaste(payload: payload)
    }

    private func insertNote(_ id: UUID) {
        guard let payload = store.payloadForInsert(noteID: id) else { return }
        executePopAndPaste(payload: payload)
    }

    private func executePopAndPaste(payload: StashStore.InsertPayload) {
        let stashStoleFocus = NSApp.isActive
        panelController.hide()

        bridge.pasteIntoActiveCursor(
            payload: payload,
            stashStoleFocus: stashStoleFocus
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .sentImage(let name):
                let unchanged = self.store.unchangedIDs(afterSending: payload)
                let removed = !unchanged.isEmpty && self.store.deleteNotes(unchanged, action: "Inserted")
                let detail = removed ? "Restore in Recently Removed" : "Card kept"
                self.panelController.showCapturedHUD(text: "Sent image to \(name) · \(detail)", event: .paste)
            case .inserted(let name):
                let unchanged = self.store.unchangedIDs(afterSending: payload)
                if !unchanged.isEmpty, self.store.deleteNotes(unchanged, action: "Inserted") {
                    let detail = unchanged == payload.ids ? "Removed from \(PanelPage.stash.title)" : "Edited cards kept"
                    self.panelController.showCapturedHUD(text: "Pasted to \(name) · \(detail)", event: .paste)
                } else {
                    self.panelController.showCapturedHUD(text: "Pasted to \(name) · Still in \(PanelPage.stash.title)")
                }
            case .unconfirmed:
                self.panelController.showCapturedHUD(text: "Check pasted images · Cards kept")
            case .copiedWithoutInput:
                self.panelController.showWithoutStealingFocus()
                self.store.pasteTargetName = nil
                self.store.flashStatus(payload.images.count > 1
                    ? "Copied · Focus T3 first, then use Return here for all images"
                    : "No focused input — copied & kept")
            case .incomplete:
                self.panelController.showWithoutStealingFocus()
                self.store.flashStatus("Paste incomplete — cards kept")
            }
        }
    }

    private func insertNotesKeepOpen() {
        guard let payload = store.payloadForInsert() else { return }
        let stashStoleFocus = NSApp.isActive

        bridge.pasteIntoActiveCursor(
            payload: payload,
            stashStoleFocus: stashStoleFocus
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .sentImage(let name):
                self.panelController.showCapturedHUD(text: "Sent image to \(name) · Card kept")
            case .inserted(let targetName):
                self.store.toggleDone(ids: self.store.unchangedIDs(afterSending: payload))
                self.panelController.showCapturedHUD(text: "Inserted → \(targetName)")
            case .unconfirmed:
                self.panelController.showCapturedHUD(text: "Check pasted images · Cards kept")
            case .copiedWithoutInput:
                self.store.pasteTargetName = nil
                self.store.flashStatus(payload.images.count > 1
                    ? "Copied · Focus T3 first, then use Return here for all images"
                    : "No focused input — copied & kept")
            case .incomplete:
                self.store.flashStatus("Paste incomplete — cards kept")
            }
        }
    }

    // MARK: - Menu Bar Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage.eatyTemplate()
                ?? NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: "Eaty")
            button.image?.isTemplate = true
            normalIcon = button.image
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        bridge.snapshotExternalTargetIfExternal()
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Show / Hide Eaty (\(hotkeyManager.shortcutLabel(for: .togglePanel)))", action: #selector(togglePanelAction), keyEquivalent: "")
            menu.addItem(withTitle: "Smart Capture (\(hotkeyManager.shortcutLabel(for: .smartCapture)))",
                         action: #selector(captureNowAction), keyEquivalent: "")
            menu.addItem(.separator())
            let title = recorder.active ? "Stop Recording" : "Start Recording"
            menu.addItem(withTitle: "\(title) (\(hotkeyManager.shortcutLabel(for: .toggleRecording)))",
                         action: #selector(toggleRecording), keyEquivalent: "")
            menu.addItem(withTitle: "Capture Full Screen…", action: #selector(captureFullScreenAction), keyEquivalent: "")
            menu.addItem(withTitle: "Capture Region…", action: #selector(captureRegionAction), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Reveal Local File", action: #selector(revealFileAction), keyEquivalent: "")
            let settings = menu.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",")
            settings.target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Eaty", action: #selector(quitAction), keyEquivalent: "")
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else if recorder.active {
            recorder.stop()
        } else {
            togglePanel()
        }
    }

    @objc private func togglePanelAction() {
        togglePanel()
    }

    @objc private func captureNowAction() {
        performSmartCapture()
    }

    @objc private func captureFullScreenAction() {
        captureFullScreenAndAnnotate()
    }

    @objc private func captureRegionAction() {
        captureRegionAndAnnotate()
    }

    @objc private func revealFileAction() {
        store.openStorageFolder()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    @objc private func showSettingsAction() {
        store.closeActionPalette()
        let window = shortcutSettingsWindow ?? ShortcutSettingsWindow(hotkeys: hotkeyManager)
        shortcutSettingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Global Shortcuts

    @objc private func toggleRecording() {
        if recorder.active {
            recorder.stop()
            return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            panelController.showCapturedHUD(text: "需要屏幕录制权限")
            return
        }
        guard let screen = ScreenGrabber.screenUnderMouse(),
              let index = NSScreen.screens.firstIndex(of: screen) else {
            panelController.showCapturedHUD(text: "Display unavailable")
            return
        }
        do {
            try recorder.start(display: index + 1, directory: URL.moviesDirectory.appending(path: "Eaty"))
            showRecordingStatus()
        } catch {
            panelController.showCapturedHUD(text: "Couldn’t start recording")
        }
    }

    private func showRecordingStatus() {
        guard let item = statusItem, let button = item.button else { return }
        item.length = NSStatusItem.variableLength
        let stopIcon = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop Recording")
        button.image = stopIcon?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        button.toolTip = "Click to stop recording"
        let start = ContinuousClock.now
        recordingClock = Task { @MainActor in
            while !Task.isCancelled {
                let seconds = start.duration(to: .now).components.seconds
                button.title = String(format: " %02lld:%02lld", seconds / 60, seconds % 60)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func setupHotkeys() {
        hotkeyManager.isRecording = { [weak self] in self?.recorder.active == true }
        hotkeyManager.onRecordingHint = { [weak self] visible in
            // Keep the stopping gesture out of the video.
            guard let self, !self.recorder.active else { return }
            self.panelController.showRecordingHint(visible)
        }
        recorder.onFinish = { [weak self] url in
            guard let self else { return }
            self.recordingClock?.cancel()
            self.recordingClock = nil
            self.statusItem?.button?.title = ""
            self.statusItem?.button?.imagePosition = .imageOnly
            self.statusItem?.length = NSStatusItem.squareLength
            self.statusItem?.button?.image = self.normalIcon
            self.statusItem?.button?.toolTip = nil
            if self.quittingAfterRecording {
                NSApp.reply(toApplicationShouldTerminate: true)
            } else if let url {
                self.openRecordingWindow(url: url)
            } else {
                self.panelController.showCapturedHUD(text: "Recording failed")
            }
        }
        hotkeyManager.onToggleRecording = { [weak self] in self?.toggleRecording() }
        hotkeyManager.onSmartCapture = { [weak self] in
            self?.performSmartCapture()
        }
        hotkeyManager.onTogglePanel = { [weak self] in
            self?.togglePanel()
        }
        hotkeyManager.start()
    }
}
