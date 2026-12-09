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
    private var statusItem: NSStatusItem?
    private var annotateControllers: [AnnotateWindowController] = []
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
        store = StashStore()
        bridge = AccessibilityBridge()

        let rootView = ContentView(
            store: store,
            targetAppNameProvider: { [weak self] in
                self?.bridge.lastExternalAppName ?? "Active Input"
            },
            captureShortcutLabel: { [hotkeyManager] in hotkeyManager.shortcutLabel(for: .smartCapture) },
            onRequestTypingFocus: { [weak self] in
                self?.bridge.snapshotExternalTargetIfExternal()
                self?.panelController.focusForTyping()
            },
            onRequestPanelFocus: { [weak self] in
                guard let self else { return }
                self.bridge.snapshotExternalTargetIfExternal()
                self.panelController.panel.makeFirstResponder(self.panelController.panel)
                self.panelController.focusForTyping()
            },
            onPopSingleNote: { [weak self] noteID in
                self?.popSingleAndInsertIntoActiveCursor(noteID: noteID)
            },
            onPopAndInsertNotes: { [weak self] fallbackID in
                self?.popAndInsertIntoActiveCursor(fallbackID: fallbackID)
            },
            onInsertNotesKeepOpen: { [weak self] fallbackID, markDone in
                self?.insertNotesKeepOpen(fallbackID: fallbackID, markDone: markDone)
            },
            onAnnotateNote: { [weak self] note in
                self?.reannotateExistingNote(note)
            },
            onEditInNewWindow: { [weak self] note in
                guard let self else { return }
                self.bridge.snapshotExternalTargetIfExternal()
                self.panelController.openEditWindow(note: note) { updated in
                    self.store.updateNote(id: note.id, content: updated)
                }
            },
            onExecuteActionItem: { [weak self] actionID in
                self?.executeActionPaletteItem(actionID)
            }
        )

        panelController = FloatingPanelController(rootView: rootView)
        panelController.onKeyEvent = { [weak self] event in
            self?.handlePanelKeyEvent(event) ?? false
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

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.stop()
        panelController?.stop()
        bridge?.stop()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Panel Show / Dismiss & Keyboard Navigation (Esc, ↑/↓, Enter)

    private func showPanelWithDefaultComposerFocus() {
        bridge.snapshotExternalTargetIfExternal()
        store.clearSelection()
        store.resetFocusToComposer()
        panelController.focusForTyping()
    }

    private func dismissPanelAndRestoreFocus() {
        store.keyboardFocusedNoteID = nil
        store.keyboardFocusedTodoID = nil
        store.isTodoHeaderFocused = false
        store.editingNoteID = nil
        store.editingTodoID = nil
        store.isTodoExpanded = false
        store.closeActionPalette()
        panelController.hide()
        bridge.reactivateLastExternalAppIfNeeded()
    }

    private func togglePanel() {
        if panelController.panel.isVisible {
            dismissPanelAndRestoreFocus()
        } else {
            showPanelWithDefaultComposerFocus()
        }
    }

    private func executeActionPaletteItem(_ actionID: String) {
        let activeNoteID: UUID? = store.keyboardFocusedNoteID
            ?? (store.selectedNoteIDs.count == 1 ? store.selectedNoteIDs.first : nil)
        let activeTodoID = store.keyboardFocusedTodoID

        withAnimation(.easeOut(duration: 0.12)) {
            store.closeActionPalette()
        }

        switch actionID {
        case "note.popInsert":
            if let noteID = activeNoteID {
                store.keyboardFocusedNoteID = nil
                popSingleAndInsertIntoActiveCursor(noteID: noteID)
            }
        case "note.copy":
            if let noteID = activeNoteID {
                store.copyNotes(asList: false, fallbackID: noteID)
            }
        case "note.copyImage":
            if let noteID = activeNoteID, let note = store.note(for: noteID), let data = store.imageData(for: note) {
                store.copyImageData(data)
            }
        case "note.annotate":
            if let noteID = activeNoteID, let note = store.note(for: noteID) {
                reannotateExistingNote(note)
            }
        case "note.edit":
            if let noteID = activeNoteID {
                store.editingNoteID = noteID
            }
        case "note.editWindow":
            if let noteID = activeNoteID, let note = store.note(for: noteID) {
                bridge.snapshotExternalTargetIfExternal()
                panelController.openEditWindow(note: note) { [weak self] updated in
                    self?.store.updateNote(id: note.id, content: updated)
                }
            }
        case "note.moveToTodo":
            if let noteID = activeNoteID {
                _ = store.moveNoteToTodo(noteID)
            }
        case "note.toggleDone":
            if let noteID = activeNoteID {
                store.toggleSingleDone(noteID)
            }
        case "note.delete":
            if let noteID = activeNoteID {
                _ = store.deleteNotes([noteID])
            }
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
        case "todo.edit":
            if let todoID = activeTodoID {
                store.editingTodoID = todoID
            }
        case "todo.delete":
            if let todoID = activeTodoID {
                _ = store.deleteTodo(todoID)
            }
        case "panel.toggleTodo":
            withAnimation(.easeOut(duration: 0.16)) {
                store.toggleTodoExpanded(focusInputWhenOpening: true)
            }
        case "panel.newTodo":
            withAnimation(.easeOut(duration: 0.16)) {
                if !store.isTodoExpanded {
                    store.toggleTodoExpanded(focusInputWhenOpening: true)
                } else {
                    store.todoFocusRequestID += 1
                }
            }
        case "panel.clearDoneTodos":
            _ = store.clearCompletedTodos()
        case "panel.copyAllMarkdown":
            store.copyAllAsMarkdown()
        case "panel.revealFiles":
            store.openStorageFolder()
        default:
            break
        }
    }

    private func handlePanelKeyEvent(_ event: NSEvent) -> Bool {
        // Never interfere with active IME composition (WeType / Apple Pinyin)
        if let tv = panelController.panel.firstResponder as? NSTextView, tv.hasMarkedText() {
            return false
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option])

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

        // Cmd+K toggles the contextual Action Palette (for focused Stash card, Todo item, or Panel)
        if mods == .command && (event.keyCode == 40 || event.charactersIgnoringModifiers?.lowercased() == "k") {
            if store.editingNoteID != nil || store.editingTodoID != nil {
                return false
            }
            withAnimation(.easeOut(duration: 0.12)) {
                store.toggleActionPalette()
            }
            if store.isActionPaletteOpen {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            return true
        }

        // When Action Palette is open, capture Esc, Up, Down, Enter strictly for the palette
        if store.isActionPaletteOpen {
            let items = store.currentActionPaletteItems(targetAppName: bridge.lastExternalAppName)
            guard mods.isEmpty else { return false }
            let shiftHeld = event.modifierFlags.contains(.shift)

            if event.keyCode == 53 && !shiftHeld { // Esc closes palette only
                withAnimation(.easeOut(duration: 0.12)) {
                    store.closeActionPalette()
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
                let idx = min(max(store.actionPaletteIndex, 0), items.count - 1)
                executeActionPaletteItem(items[idx].id)
                return true
            }
            return true
        }

        // Never interfere with inline note or todo editing
        if store.editingNoteID != nil || store.editingTodoID != nil {
            return false
        }

        guard mods.isEmpty else { return false }

        let shiftHeld = event.modifierFlags.contains(.shift)

        // Esc closes Stash and restores focus to the previous external app
        if event.keyCode == 53 && !shiftHeld {
            dismissPanelAndRestoreFocus()
            return true
        }

        // Up Arrow (126): spatial navigation upward
        // Bottom Stash Composer -> Stash cards -> Shelf input (if expanded) -> Shelf items -> Shelf header
        if event.keyCode == 126 && !shiftHeld {
            let origin: StashStore.KeyboardFocusZone
            if let tv = panelController.panel.firstResponder as? SubmittingTextView, !store.hasAnyKeyboardFocus {
                guard tv.isCaretOnFirstLine else { return false }
                origin = (tv.composerRole == .shelf) ? .shelfInput : .stashComposer
            } else {
                origin = .listItem
            }

            let destination = store.moveKeyboardFocusUp(from: origin)
            if destination == .listItem {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            return true
        }

        // Down Arrow (125): spatial navigation downward
        // Shelf header -> Shelf items -> Shelf input (if expanded) -> Stash cards -> Bottom Stash Composer
        if event.keyCode == 125 && !shiftHeld {
            let origin: StashStore.KeyboardFocusZone
            if let tv = panelController.panel.firstResponder as? SubmittingTextView, !store.hasAnyKeyboardFocus {
                if tv.composerRole == .shelf {
                    guard tv.isCaretOnLastLine else { return false }
                    origin = .shelfInput
                } else {
                    guard tv.string.isEmpty else { return false }
                    origin = .stashComposer
                }
            } else {
                origin = .listItem
            }

            let destination = store.moveKeyboardFocusDown(from: origin)
            if destination == .listItem {
                panelController.panel.makeFirstResponder(panelController.panel)
            }
            return true
        }

        // Return / Numpad Enter (36 / 76): execute primary action for whatever is highlighted
        if (event.keyCode == 36 || event.keyCode == 76) && !shiftHeld {
            if store.isTodoHeaderFocused {
                withAnimation(.easeOut(duration: 0.16)) {
                    store.toggleTodoExpanded()
                }
                panelController.panel.makeFirstResponder(panelController.panel)
                return true
            }
            if let todoID = store.keyboardFocusedTodoID {
                store.toggleTodoDone(todoID)
                return true
            }
            if let focusedID = store.keyboardFocusedNoteID {
                store.keyboardFocusedNoteID = nil
                popSingleAndInsertIntoActiveCursor(noteID: focusedID)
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
        let controller = AnnotateWindowController(
            image: image,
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
                self.panelController.showCapturedHUD(text: saved ? "Captured" : "Save failed")
                return saved
            }
        }

        controller.onCopyImage = { [weak self] pngData in
            self?.store.copyImageData(pngData)
            self?.panelController.showCapturedHUD(text: "Copied image")
        }

        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.annotateControllers.removeAll { $0 === controller }
            if restorePanelOnClose {
                self.panelController.showWithoutStealingFocus()
            }
        }

        annotateControllers.append(controller)
        controller.show()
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
                    self.panelController.showCapturedHUD(text: "Captured")
                case .inputDraft(let cleared):
                    self.panelController.showCapturedHUD(text: cleared ? "Stashed & cleared" : "Stashed draft")
                }
            case .saveFailed:
                self.panelController.showCapturedHUD(text: "Save failed — draft kept")
            case .triggerScreenshot:
                self.captureFullScreenAndAnnotate()
            case .missingAccessibilityPermission:
                self.panelController.showCapturedHUD(text: "请先在辅助功能中删掉旧 Stash 后重新勾选")
                if !self.didPromptAccessibility {
                    self.didPromptAccessibility = true
                    GlobalHotkeyManager.requestAccessibilityPrompt()
                }
            }
        }
    }

    // MARK: - Pop, Paste into Original Cursor, Remove Item Only On Success

    private func popSingleAndInsertIntoActiveCursor(noteID: UUID) {
        guard let payload = store.payloadForSingleNote(noteID) else { return }
        executePopAndPaste(payload: payload)
    }

    private func popAndInsertIntoActiveCursor(fallbackID: UUID?) {
        guard let payload = store.payloadForInsert(fallbackID: fallbackID) else { return }
        executePopAndPaste(payload: payload)
    }

    private func executePopAndPaste(payload: (text: String, imageData: Data?, ids: Set<UUID>)) {
        let stashStoleFocus = NSApp.isActive
        panelController.hide()

        bridge.pasteIntoActiveCursor(
            text: payload.text,
            imageData: payload.imageData,
            stashStoleFocus: stashStoleFocus
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .inserted:
                _ = self.store.deleteNotes(payload.ids, action: "Inserted")
            case .copiedWithoutInput:
                self.panelController.showWithoutStealingFocus()
                self.store.flashStatus("No focused input — copied & kept")
            case .incomplete:
                self.panelController.showWithoutStealingFocus()
                self.store.flashStatus("Paste incomplete — card kept")
            }
        }
    }

    private func insertNotesKeepOpen(fallbackID: UUID?, markDone: Bool) {
        guard let payload = store.payloadForInsert(fallbackID: fallbackID) else { return }
        let stashStoleFocus = NSApp.isActive

        bridge.pasteIntoActiveCursor(
            text: payload.text,
            imageData: payload.imageData,
            stashStoleFocus: stashStoleFocus
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .inserted(let targetName):
                if markDone { self.store.toggleDone(ids: payload.ids) }
                self.panelController.showCapturedHUD(text: "Inserted → \(targetName)")
            case .copiedWithoutInput:
                self.store.flashStatus("No focused input — copied & kept")
            case .incomplete:
                self.store.flashStatus("Paste incomplete — card kept")
            }
        }
    }

    // MARK: - Menu Bar Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: "Stash")
            button.image?.isTemplate = true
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
            menu.addItem(withTitle: "Show / Hide Stash", action: #selector(togglePanelAction), keyEquivalent: "")
            menu.addItem(withTitle: "Smart Capture (\(hotkeyManager.shortcutLabel(for: .smartCapture)))",
                         action: #selector(captureNowAction), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "截取整个屏幕并批注", action: #selector(captureFullScreenAction), keyEquivalent: "")
            menu.addItem(withTitle: "框选区域并批注", action: #selector(captureRegionAction), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Reveal Local File", action: #selector(revealFileAction), keyEquivalent: "")
            let settings = menu.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",")
            settings.target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Stash", action: #selector(quitAction), keyEquivalent: "")
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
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
        let window = shortcutSettingsWindow ?? ShortcutSettingsWindow(hotkeys: hotkeyManager)
        shortcutSettingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Global Shortcuts

    private func setupHotkeys() {
        hotkeyManager.onSmartCapture = { [weak self] in
            self?.performSmartCapture()
        }
        hotkeyManager.onTogglePanel = { [weak self] in
            self?.togglePanel()
        }
        hotkeyManager.start()
    }
}
