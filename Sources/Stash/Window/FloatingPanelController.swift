import AppKit
import SwiftUI

/// Hosting view that accepts the very first mouse click even when the panel is non-activating,
/// so clicking a Stash note works immediately without ever activating Stash or stealing cursor focus.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class StashFloatingPanel: NSPanel {
    static let minimumSize = NSSize(width: 290, height: 380)
    static let maximumSize = NSSize(width: 620, height: 1100)

    var onResignKey: (() -> Void)?

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = true
        self.backgroundColor = .clear
        self.isOpaque = false
        // ContentView draws the rounded edge. A window shadow adds a second rim.
        self.hasShadow = false
        self.minSize = Self.minimumSize
        self.maxSize = Self.maximumSize
        self.hidesOnDeactivate = false
        self.animationBehavior = .utilityWindow
    }
}

@MainActor
final class FloatingPanelController {
    let panel: StashFloatingPanel
    var onKeyEvent: ((NSEvent) -> Bool)?
    var onCancelPreview: (() -> Void)?
    var onShortcutHints: ((Bool) -> Void)?
    private var hintTask: Task<Void, Never>?
    var onPageSwipe: ((Bool) -> Bool)?

    private var eventMonitor: Any?
    private var pageSwipe = HorizontalPageSwipe()
    private var hudWindow: NSPanel?
    private var hudHideTask: Task<Void, Never>?
    private var editWindow: NSWindow?
    private var imagePreview: ImagePreviewPanel?

    init(rootView: some View) {
        let defaultFrame = NSRect(x: 0, y: 0, width: 344, height: 600)
        let initialFrame = ScreenGrabber.screenUnderMouse().map {
            Self.fittedPanelFrame(defaultFrame, in: $0.visibleFrame, dockRight: true)
        } ?? defaultFrame
        self.panel = StashFloatingPanel(contentRect: initialFrame)

        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.panel.contentView = hosting

        panel.onResignKey = { [weak self] in
            self?.cancelShortcutHints()
            self?.onCancelPreview?()
        }
        let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .scrollWheel, .flagsChanged, .leftMouseDown, .rightMouseDown]
        self.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyUp || event.type == .flagsChanged {
                guard self.panel.isKeyWindow || event.window === self.panel else { return event }
                if self.onKeyEvent?(event) == true { return nil }
                if event.type == .keyUp { return event }
            }
            if self.panel.isKeyWindow { self.updateShortcutHints(for: event) }
            guard event.window === self.panel else { return event }
            if event.type == .keyDown {
                return self.onKeyEvent?(event) == true ? nil : event
            }
            guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }
            if let towardShelf = self.pageSwipe.update(
                phase: event.phase, x: event.scrollingDeltaX, y: event.scrollingDeltaY
            ), self.onPageSwipe?(towardShelf) == true {
                return nil
            }
            return event
        }
    }

    // Only called for the visible key panel. Any intervening key, mouse
    // action, modifier change, loss of focus or dismissal cancels the hold.
    func updateShortcutHints(for event: NSEvent) {
        cancelShortcutHints()
        guard event.type == .flagsChanged, event.keyCode == 55 || event.keyCode == 54,
              event.modifierFlags.intersection([.command, .shift, .option, .control, .function]) == .command
        else { return }
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, (self.panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
            self.onShortcutHints?(true)
        }
    }

    private func cancelShortcutHints() {
        guard let hintTask else { return }
        hintTask.cancel()
        self.hintTask = nil
        onShortcutHints?(false)
    }

    func stop() {
        onCancelPreview?()
        cancelShortcutHints()
        if let m = eventMonitor {
            NSEvent.removeMonitor(m)
            eventMonitor = nil
        }
    }

    static func fittedPanelFrame(_ frame: NSRect, in visible: NSRect, dockRight: Bool) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = dockRight ? visible.maxX - width - 24 : frame.minX
        let y = dockRight ? visible.midY - height / 2 : frame.minY
        return NSRect(
            x: min(max(x, visible.minX), visible.maxX - width),
            y: min(max(y, visible.minY), visible.maxY - height),
            width: width,
            height: height
        )
    }

    func displayConfigurationChanged() {
        onCancelPreview?()
        fitPanelToScreen(preferPointerScreen: false)
    }

    private func fitPanelToScreen(preferPointerScreen: Bool) {
        let currentScreen = panel.screen
        let targetScreen = preferPointerScreen
            ? ScreenGrabber.screenUnderMouse() ?? currentScreen
            : currentScreen ?? ScreenGrabber.screenUnderMouse()
        guard let targetScreen else { return }

        let visible = targetScreen.visibleFrame
        guard !visible.isEmpty else { return }
        let frame = Self.fittedPanelFrame(panel.frame, in: visible, dockRight: currentScreen?.frame != targetScreen.frame)
        let maximum = StashFloatingPanel.maximumSize
        let minimum = StashFloatingPanel.minimumSize
        panel.minSize = NSSize(width: min(minimum.width, visible.width), height: min(minimum.height, visible.height))
        panel.maxSize = NSSize(width: min(maximum.width, visible.width), height: min(maximum.height, visible.height))
        if frame != panel.frame {
            panel.setFrame(frame, display: panel.isVisible)
        }
    }

    /// Summons the floating panel WITHOUT activating Stash or moving the cursor out of the active app's input box.
    func showWithoutStealingFocus() {
        fitPanelToScreen(preferPointerScreen: !panel.isVisible)
        panel.orderFrontRegardless()
    }

    func hide() {
        onCancelPreview?()
        cancelShortcutHints()
        panel.orderOut(nil)
    }

    func updateImagePreview(_ preview: StashStore.Preview?) {
        guard let preview, let image = preview.image, let screen = panel.screen ?? NSScreen.main else {
            imagePreview?.orderOut(nil)
            imagePreview = nil
            return
        }
        let window = imagePreview ?? ImagePreviewPanel()
        imagePreview = window
        window.present(image: image, caption: preview.note.content, on: screen, above: panel)
    }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            showWithoutStealingFocus()
        }
    }

    func focusForKeyboard() {
        fitPanelToScreen(preferPointerScreen: !panel.isVisible)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func setAlwaysOnTop(_ enabled: Bool) {
        panel.level = enabled ? .floating : .normal
    }

    func showRecordingHint(_ visible: Bool) {
        if visible {
            presentHUD(RecordingHint())
        } else if hudWindow?.contentView is NSHostingView<RecordingHint> {
            hudWindow?.orderOut(nil)
        }
    }

    func showCapturedHUD(text: String, event: CaptureHUD.Event = .message) {
        let hud = presentHUD(CaptureHUD(text: text, event: event))
        hudHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1050))
            guard !Task.isCancelled else { return }
            let content = hud.contentView
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                hud.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in
                    if hud.contentView === content { hud.orderOut(nil) }
                }
            }
        }
    }

    static func hudFrame(for size: NSSize, in visibleFrame: NSRect) -> NSRect {
        // AppKit measures from the bottom. Anchor the center, even when the message changes size.
        let width = min(size.width, visibleFrame.width)
        let height = min(size.height, visibleFrame.height)
        return NSRect(x: visibleFrame.midX - width / 2,
                      y: visibleFrame.minY + max(0, visibleFrame.height * 0.30 - height / 2),
                      width: width, height: height)
    }

    @discardableResult
    private func presentHUD(_ view: some View) -> NSPanel {
        hudHideTask?.cancel()
        let hosting = NSHostingView(rootView: view)
        let screen = ScreenGrabber.screenUnderMouse() ?? panel.screen
        let frame = Self.hudFrame(for: hosting.fittingSize, in: screen?.visibleFrame ?? panel.frame)

        let hud: NSPanel
        if let existing = hudWindow {
            hud = existing
        } else {
            let created = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.level = .statusBar
            created.animationBehavior = .none
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.ignoresMouseEvents = true
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            hudWindow = created
            hud = created
        }

        hud.contentView = hosting
        hud.setFrame(frame, display: true)
        hud.alphaValue = 1
        hud.orderFrontRegardless()

        return hud
    }

    func openEditWindow(note: StashNote, onSave: @escaping (String) -> Void) {
        editWindow?.close()

        let editor = PopoutNoteEditorView(initialText: note.content) { [weak self] updated in
            onSave(updated)
            self?.editWindow?.close()
            self?.editWindow = nil
        } onCancel: { [weak self] in
            self?.editWindow?.close()
            self?.editWindow = nil
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Edit Note"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.center()
        win.contentView = NSHostingView(rootView: editor)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        editWindow = win
    }
}

// The panel must already be hidden when the external app receives the paste.
struct HorizontalPageSwipe {
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var finished = true

    /// True means scroll content left to reveal the Shelf page on the right.
    mutating func update(phase: NSEvent.Phase, x deltaX: CGFloat, y deltaY: CGFloat) -> Bool? {
        if phase.contains(.began) {
            x = 0
            y = 0
            finished = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            finished = true
        }
        guard !finished, phase.contains(.began) || phase.contains(.changed) else { return nil }
        x += deltaX
        y += abs(deltaY)
        if y >= 18 && y >= abs(x) {
            finished = true
            return nil
        }
        guard abs(x) >= 42, abs(x) > y * 1.5 else { return nil }
        finished = true
        return x < 0
    }
}
