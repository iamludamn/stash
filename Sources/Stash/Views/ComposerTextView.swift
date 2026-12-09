import AppKit
import SwiftUI

enum ComposerRole {
    case stash
    case shelf
}

/// Multi-line AppKit NSTextView matching Copper's bottom composer:
/// - Return submits (Shift+Return inserts newline)
/// - Auto-grows cleanly up to max height
/// - Reports focus state so the card renders Copper's blue focus ring
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var contentHeight: CGFloat
    var placeholder: String
    var focusTrigger: Int
    var minHeight: CGFloat = 20
    var maxHeight: CGFloat = 84
    var role: ComposerRole = .stash
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = SubmittingTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.setFocused(focused)
        }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.controlAccentColor
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.placeholderText = placeholder
        textView.composerRole = role

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.recalculateHeight(for: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? SubmittingTextView else { return }

        if textView.string != text {
            textView.string = text
            context.coordinator.textUndoManager.removeAllActions()
            textView.needsDisplay = true
        }
        if textView.placeholderText != placeholder {
            textView.placeholderText = placeholder
            textView.needsDisplay = true
        }
        context.coordinator.recalculateHeight(for: textView)
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: SubmittingTextView?
        var lastFocusTrigger: Int
        let textUndoManager = UndoManager()

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusTrigger = parent.focusTrigger
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            textUndoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            tv.needsDisplay = true
            recalculateHeight(for: tv)
        }

        func recalculateHeight(for tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            if tv.bounds.width > 0 {
                tc.containerSize = NSSize(width: tv.bounds.width, height: .greatestFiniteMagnitude)
            }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height
            let inset = tv.textContainerInset.height * 2
            let target = min(max(ceil(used + inset), parent.minHeight), parent.maxHeight)
            if abs(parent.contentHeight - target) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.contentHeight = target
                }
            }
        }

        func setFocused(_ focused: Bool) {
            if parent.isFocused != focused {
                DispatchQueue.main.async {
                    self.parent.isFocused = focused
                }
            }
        }
    }
}

final class SubmittingTextView: NSTextView {
    var placeholderText: String = ""
    var composerRole: ComposerRole = .stash
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    var isCaretOnFirstLine: Bool {
        if string.isEmpty { return true }
        let loc = min(selectedRange().location, (string as NSString).length)
        let prefix = (string as NSString).substring(to: loc)
        return !prefix.contains("\n")
    }

    var isCaretOnLastLine: Bool {
        if string.isEmpty { return true }
        let ns = string as NSString
        let loc = min(selectedRange().location, ns.length)
        let suffix = ns.substring(from: loc)
        return !suffix.contains("\n")
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        // Let IME handle Return / Esc while composing marked text (e.g. Chinese/Japanese input)
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        // Return / Enter without Shift submits
        if (event.keyCode == 36 || event.keyCode == 76) && !event.modifierFlags.contains(.shift) {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.placeholderTextColor
            ]
            let inset = textContainerInset
            let rect = NSRect(
                x: inset.width,
                y: inset.height,
                width: bounds.width - inset.width * 2,
                height: bounds.height - inset.height * 2
            )
            (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
        }
    }
}
