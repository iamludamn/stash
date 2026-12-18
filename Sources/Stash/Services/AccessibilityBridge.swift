import AppKit
@preconcurrency import ApplicationServices
import Foundation

enum SmartCaptureKind: Sendable {
    case selection
    case inputDraft(cleared: Bool)
}

struct SmartCaptureResult: Sendable {
    let text: String
    let sourceApp: String?
    let kind: SmartCaptureKind
}

enum SmartCaptureOutcome: Sendable {
    case captured(SmartCaptureResult)
    case saveFailed
    case triggerScreenshot
    case missingAccessibilityPermission
}

enum PasteOutcome: Sendable {
    case inserted(appName: String)
    case sentImage(appName: String)
    case unconfirmed
    case copiedWithoutInput
    case incomplete
}

@MainActor
final class AccessibilityBridge {
    private struct ExternalTargetSnapshot {
        let app: NSRunningApplication
        let pid: pid_t
        let window: AXUIElement?
        let focusedElement: AXUIElement?
    }

    private(set) var lastExternalApp: NSRunningApplication?
    private var lastExternalTarget: ExternalTargetSnapshot?
    private var appActivationObserver: NSObjectProtocol?
    private let enhancedApps = NSHashTable<NSRunningApplication>.weakObjects()
    private var clipboardTailTask: Task<Void, Never>?
    var onExternalAppActivated: (() -> Void)?

    var lastExternalAppName: String {
        lastExternalApp?.localizedName ?? "Active Input"
    }

    /// A hint for the panel. The paste path revalidates the target before writing.
    var capturedPasteTargetName: String? {
        guard let target = lastExternalTarget, !target.app.isTerminated,
              let focused = target.focusedElement, editablePasteTarget(from: focused) != nil else { return nil }
        return lastExternalAppName
    }

    init() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            recordExternalApp(front)
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor in
                self?.handleAppActivated(app)
            }
        }
    }

    func stop() {
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
    }

    private func handleAppActivated(_ app: NSRunningApplication) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard app.processIdentifier != ownPID, app.isActive else { return }
        // The panel takes a fresh snapshot when it opens. While hidden, avoid
        // querying another process or enabling its accessibility tree.
        lastExternalApp = app
        lastExternalTarget = nil
        onExternalAppActivated?()
    }

    @discardableResult
    private func recordExternalApp(_ app: NSRunningApplication) -> Bool {
        lastExternalApp = app
        let justEnabled = enableElectronAccessibilityIfNeeded(for: app)
        let focused = focusedElement(for: app)
        let window = focusedWindow(for: app)
        lastExternalTarget = ExternalTargetSnapshot(
            app: app,
            pid: app.processIdentifier,
            window: window,
            focusedElement: focused
        )
        return justEnabled
    }

    /// Call right before Stash activates / steals focus (e.g. summoning panel, Annotate, Edit)
    /// so we remember the exact external app, window, and focused AX element to return to.
    func snapshotExternalTargetIfExternal() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        _ = recordExternalApp(front)
    }

    /// Returns focus smoothly to the previously active external app when Stash is dismissed (e.g. via Esc).
    func reactivateLastExternalAppIfNeeded() {
        guard NSApp.isActive else { return }
        let snapshot = lastExternalTarget
        guard let app = snapshot?.app ?? lastExternalApp, !app.isTerminated else { return }
        app.activate()
        if let window = snapshot?.window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        if let focused = snapshot?.focusedElement {
            AXUIElementSetAttributeValue(focused, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Enables Chromium/Electron accessibility trees (T3 Code, Feishu, Cursor, Claude, VS Code, Chrome)
    /// so AXSelectedText and focused input AXValue / AXEditableAncestor become readable.
    /// Returns true if this was the first time enabling AX for this PID (tree may need ~100ms to populate).
    @discardableResult
    func enableElectronAccessibilityIfNeeded(for app: NSRunningApplication) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let pid = app.processIdentifier
        guard !enhancedApps.contains(app) else { return false }
        enhancedApps.add(app)

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return true
    }

    private func focusedWindow(for app: NSRunningApplication) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        return elementAttribute(kAXFocusedWindowAttribute, on: appElement)
    }

    private func focusedElement(for app: NSRunningApplication) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let focused = focusedObj,
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            return (focused as! AXUIElement)
        }

        let systemWide = AXUIElementCreateSystemWide()
        var sysFocusedObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &sysFocusedObj) == .success,
           let focused = sysFocusedObj,
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let elem = (focused as! AXUIElement)
            var pid: pid_t = 0
            if AXUIElementGetPid(elem, &pid) == .success, pid == app.processIdentifier {
                return elem
            }
        }
        return nil
    }

    private func readAXString(_ attribute: String, on element: AXUIElement) -> (ok: Bool, value: String?) {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return (false, nil) }
        return (true, value as? String)
    }

    private func stringAttribute(_ attribute: String, on element: AXUIElement) -> String? {
        readAXString(attribute, on: element).value
    }

    private func boolAttribute(_ attribute: String, on element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        return nil
    }

    private func elementAttribute(_ attribute: String, on element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let cf = value,
              CFGetTypeID(cf) == AXUIElementGetTypeID() else {
            return nil
        }
        return (cf as! AXUIElement)
    }

    private func isAttributeSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private func selectedRangeLength(on element: AXUIElement) -> Int? {
        selectedRange(on: element)?.length
    }

    private func selectedRange(on element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let cf = value,
              CFGetTypeID(cf) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(cf as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private func axFrame(of element: AXUIElement) -> CGRect? {
        var frameObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &frameObj) == .success,
           let cf = frameObj,
           CFGetTypeID(cf) == AXValueGetTypeID() {
            var rect = CGRect.zero
            if AXValueGetValue(cf as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 {
                return rect
            }
        }

        var posObj: CFTypeRef?
        var sizeObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posObj) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeObj) == .success,
           let pCF = posObj, CFGetTypeID(pCF) == AXValueGetTypeID(),
           let sCF = sizeObj, CFGetTypeID(sCF) == AXValueGetTypeID() {
            var pos = CGPoint.zero
            var size = CGSize.zero
            if AXValueGetValue(pCF as! AXValue, .cgPoint, &pos),
               AXValueGetValue(sCF as! AXValue, .cgSize, &size),
               size.width > 0, size.height > 0 {
                return CGRect(origin: pos, size: size)
            }
        }
        return nil
    }

    /// Distinguishes a full-page document / code editor canvas (Notes, TextEdit, Obsidian, Feishu Docs,
    /// Notion page, Xcode/Cursor/VS Code editor) from a short chat/AI/form composer using universal AX geometry
    /// & document-window semantics (no app-specific rules).
    func isDocumentCanvas(_ editable: AXUIElement, in app: NSRunningApplication) -> Bool {
        let role = stringAttribute(kAXRoleAttribute, on: editable) ?? ""
        if role == "AXTextField" || role == "AXSearchField" || role == "AXComboBox" {
            return false
        }

        let window = elementAttribute(kAXWindowAttribute, on: editable) ?? focusedWindow(for: app)
        guard let window, let winFrame = axFrame(of: window), winFrame.height > 0 else {
            return false
        }

        // For scrollable document views (e.g. NSTextView inside NSScrollView), use the scroll viewport frame
        var viewportFrame = axFrame(of: editable)
        if let parent = elementAttribute(kAXParentAttribute, on: editable),
           (stringAttribute(kAXRoleAttribute, on: parent) ?? "") == "AXScrollArea",
           let scrollFrame = axFrame(of: parent) {
            viewportFrame = scrollFrame
        }

        guard let rawFrame = viewportFrame else { return false }
        let clipped = rawFrame.intersection(winFrame)
        let visibleHeight = clipped.isNull ? rawFrame.height : clipped.height
        let heightRatio = visibleHeight / winFrame.height

        // Signal 1: Main-viewport canvas occupying >= 50% of window height and >= 320pt tall
        if visibleHeight >= 320 && heightRatio >= 0.50 {
            return true
        }

        // Signal 2: File-backed document window (AXDocument) with a medium-large editor (>= 35% & >= 220pt).
        // Small chat/search boxes inside file-backed IDEs (~10-20% height) still work as composers.
        let hasWindowDocument = !(stringAttribute(kAXDocumentAttribute, on: window) ?? "").isEmpty
        if hasWindowDocument && visibleHeight >= 220 && heightRatio >= 0.35 {
            return true
        }

        return false
    }

    private func isSecureField(_ element: AXUIElement) -> Bool {
        let role = stringAttribute(kAXRoleAttribute, on: element) ?? ""
        let subrole = stringAttribute(kAXSubroleAttribute, on: element) ?? ""
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    enum EditableTextReadResult {
        case text(String, isComplete: Bool)
        case confirmedEmpty
        case unreadable
    }

    private static let standardTextRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"
    ]

    private static let nonEditableContainerRoles: Set<String> = [
        "AXWebArea", "AXScrollArea", "AXWindow", "AXApplication",
        "AXSheet", "AXDrawer", "AXToolbar", "AXMenuBar", "AXMenu",
        "AXList", "AXOutline", "AXTable", "AXTabGroup", "AXSplitGroup"
    ]

    private static let nonTextValueRoles: Set<String> = [
        "AXCheckBox", "AXRadioButton", "AXSlider", "AXPopUpButton",
        "AXMenuButton", "AXSwitch", "AXIncrementor", "AXProgressIndicator",
        "AXScrollBar", "AXGroup"
    ]

    private static let blockContainerRoles: Set<String> = [
        "AXGroup", "AXParagraph", "AXListItem", "AXHeading", "AXRow", "AXCell"
    ]

    /// Editors where pressing Cmd+C with an empty selection copies the entire current line.
    private static let lineCopyOnEmptySelectionBundlePrefixes: [String] = [
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.sublimetext",
        "com.jetbrains"
    ]

    /// Verifies that an AX element is genuinely editable (not a read-only NSTextView or disabled field).
    private func isActuallyEditable(_ element: AXUIElement) -> Bool {
        if isSecureField(element) { return false }
        let role = stringAttribute(kAXRoleAttribute, on: element) ?? ""
        if Self.nonEditableContainerRoles.contains(role) { return false }
        if boolAttribute(kAXEnabledAttribute, on: element) == false { return false }
        if boolAttribute("AXReadOnly", on: element) == true { return false }
        if boolAttribute("AXEditable", on: element) == false { return false }

        if isAttributeSettable(kAXValueAttribute, on: element) {
            return !Self.nonTextValueRoles.contains(role)
        }
        if isAttributeSettable(kAXSelectedTextAttribute, on: element) {
            return !Self.nonTextValueRoles.contains(role)
        }
        if let ancestor = elementAttribute("AXEditableAncestor", on: element) {
            let ancestorRole = stringAttribute(kAXRoleAttribute, on: ancestor) ?? ""
            return !isSecureField(ancestor) && !Self.nonEditableContainerRoles.contains(ancestorRole)
        }
        return false
    }

    /// Resolves the actual editable input element — including Chromium/Electron `contenteditable`
    /// editors (T3 Code, Feishu, ChatGPT, Claude, Notion, Slack) while rejecting read-only text views.
    func resolveEditableElement(from element: AXUIElement) -> AXUIElement? {
        if isSecureField(element) { return nil }

        let role = stringAttribute(kAXRoleAttribute, on: element) ?? ""

        // 1. Standard native or Chromium editable roles (must actually be editable, not read-only NSTextView)
        if Self.standardTextRoles.contains(role) {
            return isActuallyEditable(element) ? element : nil
        }

        // 2. Chromium / WebKit `AXEditableAncestor` points to enclosing contenteditable container
        if let editableAncestor = elementAttribute("AXEditableAncestor", on: element) {
            let ancestorRole = stringAttribute(kAXRoleAttribute, on: editableAncestor) ?? ""
            if !isSecureField(editableAncestor),
               !Self.nonEditableContainerRoles.contains(ancestorRole),
               boolAttribute(kAXEnabledAttribute, on: editableAncestor) != false,
               boolAttribute("AXReadOnly", on: editableAncestor) != true {
                return editableAncestor
            }
            return nil
        }

        // Never treat top-level web/window/scroll containers as text inputs
        if Self.nonEditableContainerRoles.contains(role) {
            return nil
        }

        // 3. Elements exposing an active insertion point AND verified editable
        var lineObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXInsertionPointLineNumberAttribute as CFString, &lineObj) == .success,
           isActuallyEditable(element) {
            return element
        }

        // 4. Directly settable AXValue (strictly excluding sliders, checkboxes, generic AXGroups, etc.)
        if isAttributeSettable(kAXValueAttribute, on: element),
           !Self.nonTextValueRoles.contains(role),
           isActuallyEditable(element) {
            return element
        }

        // 5. Walk up up to 3 levels in case focus landed on an inner AXStaticText / AXGroup inside a text area
        var cursor: AXUIElement? = element
        for _ in 0..<3 {
            guard let parent = cursor.flatMap({ elementAttribute(kAXParentAttribute, on: $0) }) else { break }
            let pRole = stringAttribute(kAXRoleAttribute, on: parent) ?? ""
            if Self.nonEditableContainerRoles.contains(pRole) {
                break
            }
            if Self.standardTextRoles.contains(pRole) {
                return isActuallyEditable(parent) ? parent : nil
            }
            if let editableAncestor = elementAttribute("AXEditableAncestor", on: parent) {
                let ancestorRole = stringAttribute(kAXRoleAttribute, on: editableAncestor) ?? ""
                if !isSecureField(editableAncestor),
                   !Self.nonEditableContainerRoles.contains(ancestorRole),
                   boolAttribute(kAXEnabledAttribute, on: editableAncestor) != false,
                   boolAttribute("AXReadOnly", on: editableAncestor) != true {
                    return editableAncestor
                }
                return nil
            }
            cursor = parent
        }

        return nil
    }

    /// Invisible caret-anchor sentinels inserted by rich-text editors (Slate, ProseMirror, Draft.js, Lexical, EditorKit).
    /// Deliberately excludes U+200D (ZWJ) so composite emojis are preserved intact.
    private static let invisibleSentinelScalars: Set<Unicode.Scalar> = [
        "\u{200B}", // Zero Width Space
        "\u{2060}", // Word Joiner
        "\u{FEFF}"  // Zero Width No-Break Space / BOM
    ]

    private func stripInvisibleSentinels(_ text: String) -> String {
        String(text.unicodeScalars.filter { !Self.invisibleSentinelScalars.contains($0) })
    }

    /// Reads text from a native or Chromium contenteditable input element via universal AX rules:
    /// - For structured rich-text / `contenteditable` editors (which expose descendant AX nodes),
    ///   only reads genuinely editable `AXStaticText` descendants (excluding `contenteditable="false"`
    ///   placeholders & CSS `::before` pseudo-elements that lack editable AX attributes) and ignores
    ///   zero-width caret sentinels (`\u{200B}` / `\u{FEFF}` / `\u{2060}`).
    /// - For flat native / `<input>` / `<textarea>` controls (no structured text children), uses
    ///   `AXNumberOfCharacters` + `AXStringForRange` and `AXValue`.
    func readTextFromEditableElement(_ element: AXUIElement) -> EditableTextReadResult {
        let placeholder = stringAttribute(kAXPlaceholderValueAttribute, on: element)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var anyAXSucceeded = false

        // Inspect structured rich-text subtree first (contenteditable editors expose child AXStaticText / AXGroup nodes).
        // Flat native controls (NSTextField, NSTextView, <input>, <textarea>) have no static-text/editable children
        // and fall through cleanly to AXNumberOfCharacters / AXValue below.
        var state = StaticTextCollector()
        let childrenReadable = collectEditableStaticText(from: element, depth: 0, state: &state)
        if childrenReadable {
            anyAXSucceeded = true
            if state.sawAnyStaticText || state.sawEditableContainerChild {
                let collected = stripInvisibleSentinels(state.finish())
                if !collected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // If inline non-editable text nodes (e.g. @mention / $skill chips) were skipped alongside
                    // real editable text, mark incomplete so we save without destructively clearing the chip.
                    let isComplete = !state.truncated && !state.sawSkippedNonEditableText
                    return .text(collected, isComplete: isComplete)
                }
                if !state.truncated {
                    // Structured editor where every editable text descendant is empty (any outer AXValue text
                    // came only from non-editable placeholders / CSS ::before / zero-width caret sentinels).
                    return .confirmedEmpty
                }
            }
        }

        // Strategy A (flat controls): AXNumberOfCharacters + AXStringForRange
        var countObj: CFTypeRef?
        let hasCharCount = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countObj) == .success
        let charCount = (countObj as? NSNumber)?.intValue
        if hasCharCount, let count = charCount {
            anyAXSucceeded = true
            if count == 0 {
                return .confirmedEmpty
            }
            var range = CFRange(location: 0, length: count)
            if let rangeVal = AXValueCreate(.cfRange, &range) {
                var strObj: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    element,
                    kAXStringForRangeParameterizedAttribute as CFString,
                    rangeVal,
                    &strObj
                ) == .success,
                let s = strObj as? String {
                    let cleaned = stripInvisibleSentinels(s)
                    if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // On flat controls, AXNumberOfCharacters > 0 counts real user input (even if equal to placeholder)
                        return .text(cleaned, isComplete: true)
                    }
                    return .confirmedEmpty
                }
            }
        }

        // Strategy B (flat controls): AXValue
        let valRes = readAXString(kAXValueAttribute, on: element)
        if valRes.ok {
            anyAXSucceeded = true
            if let raw = valRes.value {
                let cleaned = stripInvisibleSentinels(raw)
                let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                let isRealTypedValue = (charCount ?? 0) > 0
                if !trimmed.isEmpty && (isRealTypedValue || trimmed != placeholder) {
                    return .text(cleaned, isComplete: true)
                }
            }
        }

        return anyAXSucceeded ? .confirmedEmpty : .unreadable
    }

    private struct StaticTextCollector {
        var lines: [String] = []
        var currentLine: String = ""
        var inBlock: Bool = false
        var blockHasContent: Bool = false
        var nodeCount: Int = 0
        var truncated: Bool = false
        var sawAnyStaticText: Bool = false
        var sawEditableContainerChild: Bool = false
        var sawSkippedNonEditableText: Bool = false

        mutating func appendInline(_ text: String) {
            currentLine += text
            blockHasContent = true
            nodeCount += 1
        }

        mutating func enterBlock() {
            if !currentLine.isEmpty {
                lines.append(currentLine)
                currentLine = ""
            }
            inBlock = true
            blockHasContent = false
        }

        mutating func exitBlock() {
            if !currentLine.isEmpty {
                lines.append(currentLine)
                currentLine = ""
            } else if inBlock && !lines.isEmpty && !blockHasContent {
                // Preserve intentional blank paragraph lines between blocks
                lines.append("")
            }
            inBlock = false
            blockHasContent = false
        }

        mutating func finish() -> String {
            if !currentLine.isEmpty {
                lines.append(currentLine)
                currentLine = ""
            }
            // Drop trailing empty lines from empty trailing sentinel blocks
            while let last = lines.last, last.isEmpty {
                lines.removeLast()
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Returns true if a descendant AXStaticText node represents real user-editable content
    /// rather than a non-editable placeholder (`contenteditable="false"` / CSS `::before` pseudo-element).
    /// Note: Do NOT check `AXEditableAncestor` here because Chromium reports the outer editable root
    /// even for `contenteditable="false"` placeholder descendants; only editable text nodes have
    /// settable `AXValue` / `AXSelectedText`.
    private func isEditableStaticTextNode(_ node: AXUIElement) -> Bool {
        if isAttributeSettable(kAXValueAttribute, on: node) { return true }
        if isAttributeSettable(kAXSelectedTextAttribute, on: node) { return true }
        return false
    }

    @discardableResult
    private func collectEditableStaticText(from element: AXUIElement, depth: Int, state: inout StaticTextCollector) -> Bool {
        if depth >= 6 || state.nodeCount >= 200 {
            state.truncated = true
            return true
        }

        let role = stringAttribute(kAXRoleAttribute, on: element) ?? ""
        if role == "AXStaticText" {
            state.sawAnyStaticText = true
            guard isEditableStaticTextNode(element) else {
                // Non-editable static text inside an editable root (placeholder / ::before / @mention chip)
                if let skippedVal = readAXString(kAXValueAttribute, on: element).value,
                   !stripInvisibleSentinels(skippedVal).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state.sawSkippedNonEditableText = true
                }
                return true
            }
            let res = readAXString(kAXValueAttribute, on: element)
            if let val = res.value, !val.isEmpty {
                state.appendInline(val)
            }
            return res.ok
        }

        var childrenObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenObj) == .success,
              let children = childrenObj as? [AXUIElement] else {
            return false
        }

        if depth > 0,
           Self.blockContainerRoles.contains(role),
           (isAttributeSettable(kAXValueAttribute, on: element) || isAttributeSettable(kAXSelectedTextAttribute, on: element)) {
            state.sawEditableContainerChild = true
        }

        let isBlock = depth > 0 && Self.blockContainerRoles.contains(role)
        if isBlock {
            state.enterBlock()
        }

        for child in children {
            if state.truncated { break }
            collectEditableStaticText(from: child, depth: depth + 1, state: &state)
        }

        if isBlock {
            state.exitBlock()
        }
        return true
    }

    /// Safely clears a confirmed non-empty, verified-editable element.
    /// Returns true ONLY when read-back confirms the input is actually empty.
    /// Never fires unscoped global Cmd+A.
    private func clearEditableElement(
        _ editable: AXUIElement,
        expectedPID: pid_t,
        expectedDraft: String
    ) async -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID,
              isActuallyEditable(editable) else {
            return false
        }

        // Verify the input still holds the draft we just saved
        if case .text(let current, _) = readTextFromEditableElement(editable), current != expectedDraft {
            return false
        }

        // 1. Direct AXValue clear (pure AX, works on native AppKit & standard inputs)
        if AXUIElementSetAttributeValue(editable, kAXValueAttribute as CFString, "" as CFTypeRef) == .success {
            try? await Task.sleep(for: .milliseconds(35))
            if case .confirmedEmpty = readTextFromEditableElement(editable) {
                return true
            }
        }

        // 2. Pure AX range select + AXSelectedText = "" (zero global keystrokes!)
        var countObj: CFTypeRef?
        let count: Int
        if AXUIElementCopyAttributeValue(editable, kAXNumberOfCharactersAttribute as CFString, &countObj) == .success,
           let axCount = (countObj as? NSNumber)?.intValue, axCount > 0 {
            count = axCount
        } else {
            count = expectedDraft.utf16.count
        }

        guard count > 0 else { return false }

        var range = CFRange(location: 0, length: count)
        guard let rangeVal = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(editable, kAXSelectedTextRangeAttribute as CFString, rangeVal) == .success else {
            return false
        }

        if AXUIElementSetAttributeValue(editable, kAXSelectedTextAttribute as CFString, "" as CFTypeRef) == .success {
            try? await Task.sleep(for: .milliseconds(35))
            if case .confirmedEmpty = readTextFromEditableElement(editable) {
                return true
            }
        }

        // 3. Scoped Backspace ONLY when AXSelectedTextRange actually selected text inside THIS exact element
        // AND the user hasn't switched apps or controls while releasing Shift.
        let selectedNow = readAXString(kAXSelectedTextAttribute, on: editable).value ?? ""
        guard !selectedNow.isEmpty else { return false }

        await waitForModifiersReleased()

        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == expectedPID,
              let stillFocused = focusedElement(for: front),
              let stillEditable = resolveEditableElement(from: stillFocused),
              CFEqual(stillEditable, editable),
              isActuallyEditable(stillEditable) else {
            return false
        }

        let stillSelected = readAXString(kAXSelectedTextAttribute, on: stillEditable).value ?? ""
        guard !stillSelected.isEmpty else { return false }

        postKeyCombo(keyCode: 51, flags: []) // Backspace (scoped strictly to AXSelectedTextRange)
        try? await Task.sleep(for: .milliseconds(50))

        if case .confirmedEmpty = readTextFromEditableElement(stillEditable) {
            return true
        }
        return false
    }

    // MARK: - 1. Unified Smart Capture (Left Shift + Right Shift)
    // Priority:
    //   1) Highlighted text selection -> persist selection (never alters app)
    //   2) Focused editable input field with non-empty text -> persist draft FIRST, then clear if persisted & complete
    //   3) No selection AND (not in an input OR input is empty) -> trigger fullscreen screenshot + annotate

    func smartCapture(
        clearInputAfter: Bool,
        persistCaptured: @escaping @MainActor (SmartCaptureResult) -> Bool,
        completion: @escaping @MainActor (SmartCaptureOutcome) -> Void
    ) {
        guard AXIsProcessTrusted() else {
            completion(.missingAccessibilityPermission)
            return
        }

        guard let front = NSWorkspace.shared.frontmostApplication else {
            completion(.triggerScreenshot)
            return
        }

        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            completion(.triggerScreenshot)
            return
        }

        let justEnabledAX = recordExternalApp(front)
        Task { @MainActor in
            if justEnabledAX {
                try? await Task.sleep(for: .milliseconds(100))
            }
            await self.performSmartCaptureInspection(
                for: front,
                clearInputAfter: clearInputAfter,
                persistCaptured: persistCaptured,
                completion: completion
            )
        }
    }

    private func inspectSelection(on element: AXUIElement, editable: AXUIElement?) -> (confirmedNoSelection: Bool, rawSelection: String?) {
        let selRes = readAXString(kAXSelectedTextAttribute, on: element)
        if selRes.ok {
            let raw = selRes.value ?? ""
            if !raw.isEmpty {
                return (false, raw)
            }
            if let len = selectedRangeLength(on: element), len > 0 {
                return (false, " ")
            }
            return (true, nil)
        }

        if let editable {
            let editSelRes = readAXString(kAXSelectedTextAttribute, on: editable)
            if editSelRes.ok {
                let raw = editSelRes.value ?? ""
                if !raw.isEmpty {
                    return (false, raw)
                }
                if let len = selectedRangeLength(on: editable), len > 0 {
                    return (false, " ")
                }
                return (true, nil)
            }
        }

        return (false, nil)
    }

    private func performSmartCaptureInspection(
        for front: NSRunningApplication,
        clearInputAfter: Bool,
        persistCaptured: @escaping @MainActor (SmartCaptureResult) -> Bool,
        completion: @escaping @MainActor (SmartCaptureOutcome) -> Void
    ) async {
        let sourceApp = front.localizedName
        var axConfirmedNoSelection = false
        var editableElement: AXUIElement?

        if let element = focusedElement(for: front) {
            if isSecureField(element) {
                completion(.triggerScreenshot)
                return
            }

            editableElement = resolveEditableElement(from: element)

            // Priority 1: Non-empty raw selection via AX (check raw length BEFORE trimming so whitespace selection never falls into draft-clear!)
            let sel = inspectSelection(on: element, editable: editableElement)
            if let rawSelection = sel.rawSelection {
                if rawSelection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // User selected whitespace only — do NOT clear their input draft
                    completion(.triggerScreenshot)
                    return
                }
                let result = SmartCaptureResult(text: rawSelection, sourceApp: sourceApp, kind: .selection)
                if persistCaptured(result) {
                    completion(.captured(result))
                } else {
                    completion(.saveFailed)
                }
                return
            }
            axConfirmedNoSelection = sel.confirmedNoSelection

            // Priority 2: Focused verified-editable input field (native or Chromium contenteditable)
            if let editable = editableElement {
                // In full-page document/code canvases with no text selection, skip draft capture
                // and go straight to screenshot so we never swipe/clear an entire note or source file.
                if isDocumentCanvas(editable, in: front) {
                    completion(.triggerScreenshot)
                    return
                }

                switch readTextFromEditableElement(editable) {
                case .text(let draft, let isComplete):
                    // Fallback safety guard when AX geometry is unavailable on very long text
                    if axFrame(of: editable) == nil {
                        let lineCount = draft.split(separator: "\n", omittingEmptySubsequences: false).count
                        if draft.count > 2000 || lineCount > 25 {
                            completion(.triggerScreenshot)
                            return
                        }
                    }

                    // Persist FIRST before ever touching or clearing the user's input box!
                    let initialResult = SmartCaptureResult(
                        text: draft,
                        sourceApp: sourceApp,
                        kind: .inputDraft(cleared: false)
                    )
                    guard persistCaptured(initialResult) else {
                        completion(.saveFailed)
                        return
                    }

                    var actuallyCleared = false
                    if clearInputAfter && isComplete {
                        actuallyCleared = await clearEditableElement(
                            editable,
                            expectedPID: front.processIdentifier,
                            expectedDraft: draft
                        )
                    }
                    completion(.captured(SmartCaptureResult(
                        text: draft,
                        sourceApp: sourceApp,
                        kind: .inputDraft(cleared: actuallyCleared)
                    )))
                    return
                case .confirmedEmpty, .unreadable:
                    completion(.triggerScreenshot)
                    return
                }
            }
        }

        // If AX confirmed no selection AND focus is NOT in any editable input -> instant screenshot!
        if axConfirmedNoSelection {
            completion(.triggerScreenshot)
            return
        }

        // Skip synthetic Cmd+C fallback for editors where Cmd+C with no selection copies the whole current line
        if let bundleID = front.bundleIdentifier,
           Self.lineCopyOnEmptySelectionBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
            completion(.triggerScreenshot)
            return
        }

        // Non-AX selection fallback ONLY (e.g. terminals like Ghostty/Alacritty that don't expose AXSelectedText).
        // Never sends Cmd+A — only Cmd+C to read an existing selection.
        await waitForModifiersReleased()
        if let copiedSelection = await runSerializedClipboard({
            await self.copySelectionViaSyntheticCmdC()
        }) {
            let result = SmartCaptureResult(text: copiedSelection, sourceApp: sourceApp, kind: .selection)
            if persistCaptured(result) {
                completion(.captured(result))
            } else {
                completion(.saveFailed)
            }
            return
        }

        completion(.triggerScreenshot)
    }

    // MARK: - 2. Paste Directly Into Original Cursor Without Losing Focus

    func pasteIntoActiveCursor(
        payload: StashStore.InsertPayload,
        stashStoleFocus: Bool,
        completion: @escaping @MainActor (PasteOutcome) -> Void
    ) {
        guard !payload.images.isEmpty || !payload.text.isEmpty else {
            completion(.incomplete)
            return
        }
        let originalChange = NSPasteboard.general.changeCount
        let targetSnapshot = stashStoleFocus ? lastExternalTarget : nil
        let targetApp = stashStoleFocus ? targetSnapshot?.app : NSWorkspace.shared.frontmostApplication
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetInput: AXUIElement?
        if let targetApp, targetApp.processIdentifier != ownPID {
            let focused = stashStoleFocus ? targetSnapshot?.focusedElement : focusedElement(for: targetApp)
            targetInput = focused.flatMap(editablePasteTarget)
        } else {
            targetInput = nil
        }

        Task { @MainActor in
            let outcome: PasteOutcome = await self.runSerializedClipboard {
                let pb = NSPasteboard.general
                guard pb.changeCount == originalChange else { return .incomplete }
                guard let targetApp, let targetInput, !targetApp.isTerminated else {
                    return payload.write(to: pb) ? .copiedWithoutInput : .incomplete
                }
                if stashStoleFocus {
                    await self.restoreTargetFocus(targetApp, snapshot: targetSnapshot)
                }

                guard self.isFocusedPasteTarget(targetInput, in: targetApp),
                      pb.changeCount == originalChange else { return .incomplete }

                let canVerify = !payload.images.isEmpty && !payload.usesSeparateAttachments(in: targetApp.bundleIdentifier)
                let start = canVerify ? self.selectedRange(on: targetInput) : nil
                guard pb.changeCount == originalChange else { return .incomplete }
                return await Self.deliver(payload, to: pb, bundleID: targetApp.bundleIdentifier,
                    appName: targetApp.localizedName ?? "Active Input",
                    focused: { self.isFocusedPasteTarget(targetInput, in: targetApp) },
                    paste: {
                        guard self.postKeyCombo(keyCode: 9, flags: .maskCommand) else { return false }
                        try? await Task.sleep(for: .milliseconds(300))
                        return true
                    },
                    receipt: { self.insertedSpan(in: targetInput, from: start) })
            }
            completion(outcome)
        }
    }

    private func insertedSpan(in input: AXUIElement, from start: CFRange?) -> NSAttributedString? {
        guard let start, start.location >= 0, let end = selectedRange(on: input),
              end.length == 0, end.location > start.location else { return nil }
        var range = CFRange(location: start.location, length: end.location - start.location)
        var result: CFTypeRef?
        guard let value = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(input,
                  kAXAttributedStringForRangeParameterizedAttribute as CFString, value, &result) == .success
        else { return nil }
        return result as? NSAttributedString
    }

    /// Keep the entire sequence in one serialized operation. The receiver may
    /// change focus or the user may copy something else between any two steps.
    static func deliver(_ payload: StashStore.InsertPayload, to board: NSPasteboard, bundleID: String?,
                        appName: String, focused: () -> Bool, paste: () async -> Bool,
                        receipt: () -> NSAttributedString?) async -> PasteOutcome {
        var owned = board.changeCount
        let saved = snapshotPasteboard(board)
        guard board.changeCount == owned else { return .incomplete }
        var wrote = false
        defer {
            if wrote { restorePasteboardIfOwned(board, items: saved, expectedChangeCount: owned) }
        }
        for step in payload.steps(for: bundleID) {
            guard !Task.isCancelled, focused(), board.changeCount == owned else { return .incomplete }
            let success: Bool
            switch step {
            case .document:
                success = payload.write(to: board)
            case .text(let text):
                board.clearContents()
                success = board.setString(text, forType: .string)
            case .image(let data):
                if payload.notes.count == 1 {
                    success = StashStore.InsertPayload.writeImage(data, to: board)
                } else {
                    board.clearContents()
                    success = board.setData(data, forType: .png)
                }
            }
            owned = board.changeCount
            wrote = true
            guard success, focused(), board.changeCount == owned else { return .incomplete }
            guard await paste(), !Task.isCancelled, focused(),
                  board.changeCount == owned else { return .incomplete }
        }
        if !payload.images.isEmpty {
            // T3 stores attachments separately. The text field cannot confirm
            // that every upload arrived, even if its numbered text matches.
            guard !payload.usesSeparateAttachments(in: bundleID) else { return .unconfirmed }
            let inserted = receipt()
            guard !Task.isCancelled, focused(), board.changeCount == owned else { return .incomplete }
            // An attachment tray can accept a single image without moving the caret.
            // Distinguish dispatch from verified insertion, and reject contrary evidence.
            if inserted == nil, payload.imageData != nil, payload.text.isEmpty {
                return .sentImage(appName: appName)
            }
            guard let inserted, payload.matchesInsertion(inserted) else { return .unconfirmed }
        }
        return .inserted(appName: appName)
    }

    private func editablePasteTarget(from focused: AXUIElement) -> AXUIElement? {
        guard let input = resolveEditableElement(from: focused),
              boolAttribute("AXEditable", on: input) != false else { return nil }
        return input
    }

    private func isFocusedPasteTarget(_ expected: AXUIElement, in app: NSRunningApplication) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focused = focusedElement(for: app),
              let input = editablePasteTarget(from: focused),
              CFEqual(input, expected) else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private func restoreTargetFocus(_ app: NSRunningApplication, snapshot: ExternalTargetSnapshot?) async {
        app.activate()
        if let window = snapshot?.window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }

        let targetPID = app.processIdentifier
        let stepMs = 20
        var waited = 0
        while waited < 360 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                if let focused = snapshot?.focusedElement {
                    AXUIElementSetAttributeValue(focused, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                }
                // Brief settle beat for Electron/AppKit responder chain after window activation
                try? await Task.sleep(for: .milliseconds(60))
                return
            }
            try? await Task.sleep(for: .milliseconds(stepMs))
            waited += stepMs
        }
    }

    // MARK: - Serialized Clipboard Queue & Pasteboard Helpers

    private func runSerializedClipboard<T: Sendable>(_ operation: @escaping @MainActor () async -> T) async -> T {
        let previous = clipboardTailTask
        var resultBox: T!
        let task = Task { @MainActor in
            if let previous {
                await previous.value
            }
            resultBox = await operation()
        }
        clipboardTailTask = task
        await task.value
        return resultBox
    }

    // MARK: - Synthetic Key & Pasteboard Helpers

    private func waitForModifiersReleased(timeoutMs: Int = 380) async {
        let stepMs = 20
        var waited = 0
        let watchedMask: CGEventFlags = [.maskShift, .maskCommand, .maskAlternate, .maskControl]
        while waited < timeoutMs {
            let cgFlags = CGEventSource.flagsState(.combinedSessionState).intersection(watchedMask)
            let nsFlags = NSEvent.modifierFlags.intersection([.shift, .command, .option, .control])
            if cgFlags.isEmpty && nsFlags.isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(stepMs))
            waited += stepMs
        }
    }

    private func copySelectionViaSyntheticCmdC() async -> String? {
        let pb = NSPasteboard.general
        let previousChangeCount = pb.changeCount
        let savedItems = Self.snapshotPasteboard(pb)

        postKeyCombo(keyCode: 8, flags: .maskCommand) // Cmd+C (never Cmd+A)
        try? await Task.sleep(for: .milliseconds(90))

        let postCopyChangeCount = pb.changeCount
        guard postCopyChangeCount != previousChangeCount else { return nil }
        defer { Self.restorePasteboardIfOwned(pb, items: savedItems, expectedChangeCount: postCopyChangeCount) }
        guard let captured = pb.string(forType: .string),
              !captured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return captured
    }

    @discardableResult
    private func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private static func snapshotPasteboard(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    /// Restores the original clipboard ONLY if nobody else modified the clipboard since Stash wrote to it.
    /// Explicitly restores an empty clipboard when the original clipboard was empty.
    private static func restorePasteboardIfOwned(
        _ pb: NSPasteboard,
        items: [[NSPasteboard.PasteboardType: Data]],
        expectedChangeCount: Int
    ) {
        guard pb.changeCount == expectedChangeCount else { return }
        pb.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(restored)
    }
}
