import AppKit
import AVKit

// MARK: - Annotation Model (Inherited from T3Shot, T3 integration removed)

enum AnnotationMark {
    case arrow(CGPoint, CGPoint)
    case rect(CGRect)
    case text(CGPoint, String)
}

final class AnnotateCanvas: NSView {
    let image: NSImage
    let iw: CGFloat
    let ih: CGFloat
    var marks: [AnnotationMark] = []
    var tool: Int = 0 // 0 = rectangle, 1 = arrow, 2 = text
    var zoom: CGFloat = 1 {
        didSet {
            zoom = min(8, max(1, zoom))
            clampPan()
            needsDisplay = true
        }
    }
    private var pan = CGPoint.zero
    var current: AnnotationMark?
    private var startPt = CGPoint.zero
    private var isSpacePressed = false
    private var isPanning = false
    private var lastPanPoint = CGPoint.zero

    override var acceptsFirstResponder: Bool { true }

    init(image: NSImage) {
        self.image = image
        let rep = image.representations.first
        iw = CGFloat(rep?.pixelsWide ?? Int(image.size.width))
        ih = CGFloat(rep?.pixelsHigh ?? Int(image.size.height))
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Insets reserved for floating top toolbar and caption panel.
    var insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) {
        didSet { needsDisplay = true }
    }

    private var fitRect: CGRect {
        CGRect(
            x: insets.left,
            y: insets.bottom,
            width: max(bounds.width - insets.left - insets.right, 1),
            height: max(bounds.height - insets.top - insets.bottom, 1)
        )
    }

    private var scale: CGFloat {
        min(fitRect.width / iw, fitRect.height / ih, 1.5 / (window?.backingScaleFactor ?? 2)) * zoom
    }

    private var origin: CGPoint {
        CGPoint(
            x: fitRect.midX - iw * scale / 2 + pan.x,
            y: fitRect.midY - ih * scale / 2 + pan.y
        )
    }

    private let cornerRadius: CGFloat = 12
    private static let backdrop = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? EatyInk.darkPage : EatyInk.lightPage
    }
    private var lineWidth: CGFloat { max(4, iw / 300) }

    /// Shared drawing routine in image pixel coordinates for both preview and PNG export.
    func drawContent() {
        image.draw(in: CGRect(x: 0, y: 0, width: iw, height: ih))
        let red = NSColor(calibratedRed: 1, green: 0.17, blue: 0.17, alpha: 1)
        red.setStroke()

        for mark in marks + (current.map { [$0] } ?? []) {
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round

            switch mark {
            case .arrow(let from, let to):
                let angle = atan2(to.y - from.y, to.x - from.x)
                let head = max(lineWidth * 4, iw / 80)
                path.move(to: from)
                path.line(to: to)
                path.move(to: CGPoint(x: to.x - head * cos(angle - .pi / 6), y: to.y - head * sin(angle - .pi / 6)))
                path.line(to: to)
                path.line(to: CGPoint(x: to.x - head * cos(angle + .pi / 6), y: to.y - head * sin(angle + .pi / 6)))
            case .text(let point, let text):
                let font = NSFont.boldSystemFont(ofSize: max(24, iw / 40))
                (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: red])
                continue
            case .rect(let r):
                path.appendRect(r)
            }
            path.stroke()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.backdrop.setFill()
        bounds.fill()

        let imgRect = CGRect(x: origin.x, y: origin.y, width: iw * scale, height: ih * scale)
        let rounded = CGPath(roundedRect: imgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -6),
            blur: 24,
            color: NSColor.black.withAlphaComponent(0.35).cgColor
        )
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.addPath(rounded)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.clip()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: scale, y: scale)
        drawContent()
        ctx.restoreGState()
    }

    private func imagePoint(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(
            x: min(max((p.x - origin.x) / scale, 0), iw),
            y: min(max((p.y - origin.y) / scale, 0), ih)
        )
    }

    override func resetCursorRects() {
        let cursor: NSCursor = isPanning ? .closedHand : (isSpacePressed ? .openHand : .crosshair)
        addCursorRect(bounds, cursor: cursor)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && !event.isARepeat { // Space -> hand pan mode
            isSpacePressed = true
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpacePressed = false
            isPanning = false
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyUp(with: event)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if isSpacePressed {
            isPanning = true
            lastPanPoint = convert(e.locationInWindow, from: nil)
            window?.invalidateCursorRects(for: self)
            return
        }
        startPt = imagePoint(e)
        if tool == 2 {
            let alert = NSAlert()
            alert.messageText = "文字批注"
            alert.informativeText = "输入要添加到图片上的文字"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            alert.accessoryView = field
            alert.addButton(withTitle: "添加")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
                marks.append(.text(startPt, field.stringValue))
                needsDisplay = true
            }
            return
        }
        current = tool == 1 ? .arrow(startPt, startPt) : .rect(CGRect(origin: startPt, size: .zero))
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        if isPanning {
            let p = convert(e.locationInWindow, from: nil)
            pan.x += p.x - lastPanPoint.x
            pan.y += p.y - lastPanPoint.y
            lastPanPoint = p
            clampPan()
            needsDisplay = true
            return
        }
        let p = imagePoint(e)
        if tool == 1 {
            current = .arrow(startPt, p)
        } else {
            current = .rect(
                CGRect(
                    x: min(startPt.x, p.x),
                    y: min(startPt.y, p.y),
                    width: abs(p.x - startPt.x),
                    height: abs(p.y - startPt.y)
                )
            )
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if isPanning {
            isPanning = false
            window?.invalidateCursorRects(for: self)
            return
        }
        if let c = current {
            marks.append(c)
        }
        current = nil
        needsDisplay = true
    }

    override func rightMouseDown(with e: NSEvent) {
        guard zoom > 1 else { super.rightMouseDown(with: e); return }
        isPanning = true
        lastPanPoint = convert(e.locationInWindow, from: nil)
        window?.invalidateCursorRects(for: self)
    }

    override func rightMouseDragged(with e: NSEvent) {
        guard isPanning else { super.rightMouseDragged(with: e); return }
        let p = convert(e.locationInWindow, from: nil)
        pan.x += p.x - lastPanPoint.x
        pan.y += p.y - lastPanPoint.y
        lastPanPoint = p
        clampPan()
        needsDisplay = true
    }

    override func rightMouseUp(with e: NSEvent) {
        if isPanning {
            isPanning = false
            window?.invalidateCursorRects(for: self)
        } else {
            super.rightMouseUp(with: e)
        }
    }

    override func otherMouseDown(with e: NSEvent) {
        guard zoom > 1 else { super.otherMouseDown(with: e); return }
        isPanning = true
        lastPanPoint = convert(e.locationInWindow, from: nil)
        window?.invalidateCursorRects(for: self)
    }

    override func otherMouseDragged(with e: NSEvent) {
        guard isPanning else { super.otherMouseDragged(with: e); return }
        let p = convert(e.locationInWindow, from: nil)
        pan.x += p.x - lastPanPoint.x
        pan.y += p.y - lastPanPoint.y
        lastPanPoint = p
        clampPan()
        needsDisplay = true
    }

    override func otherMouseUp(with e: NSEvent) {
        if isPanning {
            isPanning = false
            window?.invalidateCursorRects(for: self)
        } else {
            super.otherMouseUp(with: e)
        }
    }

    /// Trackpad two-finger pinch to zoom anchored at cursor position.
    override func magnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        let factor = max(0.5, 1 + event.magnification)
        zoomAt(anchor: anchor, factor: factor)
    }

    /// Trackpad two-finger double-tap smart zoom toggle (1x <-> 2.2x) anchored at cursor.
    override func smartMagnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        if zoom > 1.05 {
            resetZoom()
        } else {
            zoomAt(anchor: anchor, factor: 2.2 / zoom)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        let scaleMult: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        let dx = event.scrollingDeltaX * scaleMult
        let dy = event.scrollingDeltaY * scaleMult

        // Cmd+Scroll or Option+Scroll zooms smoothly around cursor
        if mods.contains(.command) || mods.contains(.option) {
            let anchor = convert(event.locationInWindow, from: nil)
            let directionalY = event.isDirectionInvertedFromDevice ? -dy : dy
            let zoomDelta = directionalY * (event.hasPreciseScrollingDeltas ? 0.006 : 0.015)
            let factor = exp(zoomDelta)
            zoomAt(anchor: anchor, factor: factor)
            return
        }

        // Pan canvas when zoomed in; invert Y because AppKit NSView Y increases upward while scrollingDeltaY increases downward
        if zoom > 1 {
            pan.x += dx
            pan.y -= dy
            clampPan()
            needsDisplay = true
        }
    }

    private func zoomAt(anchor: CGPoint, factor: CGFloat) {
        let oldScale = scale
        let oldOrigin = origin
        let imgX = (anchor.x - oldOrigin.x) / oldScale
        let imgY = (anchor.y - oldOrigin.y) / oldScale

        let nextZoom = min(8, max(1, zoom * factor))
        zoom = nextZoom
        if nextZoom <= 1.001 {
            pan = .zero
        } else {
            let newScale = scale
            pan.x = anchor.x - fitRect.midX + (iw / 2 - imgX) * newScale
            pan.y = anchor.y - fitRect.midY + (ih / 2 - imgY) * newScale
            clampPan()
        }
        needsDisplay = true
    }

    private func clampPan() {
        if zoom <= 1.001 {
            pan = .zero
            return
        }
        let scaledW = iw * scale
        let scaledH = ih * scale
        let maxPanX = max((scaledW - fitRect.width) / 2 + 80, 0)
        let maxPanY = max((scaledH - fitRect.height) / 2 + 80, 0)
        pan.x = min(max(pan.x, -maxPanX), maxPanX)
        pan.y = min(max(pan.y, -maxPanY), maxPanY)
    }

    func changeZoom(_ factor: CGFloat) {
        zoomAt(anchor: CGPoint(x: fitRect.midX, y: fitRect.midY), factor: factor)
    }

    func resetZoom() {
        zoom = 1
        pan = .zero
        needsDisplay = true
    }

    func undo() {
        if !marks.isEmpty {
            marks.removeLast()
            needsDisplay = true
        }
    }

    func clear() {
        marks.removeAll()
        needsDisplay = true
    }

    func exportPNG() -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(iw),
            pixelsHigh: Int(ih),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        drawContent()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - Placeholder Text View

final class AnnotatePlaceholderTextView: NSTextView {
    private final class PassThroughLabel: NSTextField {
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }

    private let hint = PassThroughLabel(labelWithString: "写点说明，随截图一起存入 Eaty…")
    var placeholder: String {
        get { hint.stringValue }
        set { hint.stringValue = newValue; needsLayout = true }
    }
    override var string: String { didSet { syncHint() } }

    override func didChangeText() {
        super.didChangeText()
        syncHint()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard hint.superview == nil else { return }
        hint.textColor = .placeholderTextColor
        hint.font = font ?? .systemFont(ofSize: 14)
        addSubview(hint)
        syncHint()
    }

    override func layout() {
        super.layout()
        hint.font = font ?? .systemFont(ofSize: 14)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5),
            y: textContainerInset.height
        )
    }

    func handleEditShortcut(_ key: String?, shifted: Bool) -> Bool {
        switch (key, shifted) {
        case ("a", false): selectAll(nil)
        case ("c", false): copy(nil)
        case ("x", false): cut(nil)
        case ("v", false): paste(nil)
        case ("z", false) where undoManager?.canUndo == true: undoManager?.undo()
        case ("z", true) where undoManager?.canRedo == true: undoManager?.redo()
        default: return false
        }
        return true
    }

    private func syncHint() {
        hint.isHidden = !string.isEmpty
        needsLayout = true
    }
}

// MARK: - Annotation controls

private final class AnnotationPaper: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = (dark ? EatyInk.darkPaper : EatyInk.lightPaper).cgColor
        layer?.borderColor = NSColor.labelColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

enum AnnotateUI {
    @MainActor
    static func paper(_ content: NSView, radius: CGFloat) -> NSView {
        let v = AnnotationPaper()
        v.wantsLayer = true
        v.layer?.cornerRadius = radius
        v.layer?.cornerCurve = .continuous
        v.layer?.borderWidth = 1.3
        v.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            content.topAnchor.constraint(equalTo: v.topAnchor),
            content.bottomAnchor.constraint(equalTo: v.bottomAnchor)
        ])
        return v
    }

    static func symbol(
        _ name: String,
        _ size: CGFloat = 15,
        _ weight: NSFont.Weight = .medium
    ) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }
}

// MARK: - Screenshot and recording review

@MainActor
final class CaptureWindowController: NSObject, NSWindowDelegate {
    enum Media {
        case screenshot(NSImage)
        case recording(URL)
    }

    let window: NSWindow
    private let canvas: AnnotateCanvas?
    private let recordingURL: URL?
    private var playerView: AVPlayerView?
    let note = AnnotatePlaceholderTextView()
    private let hintLabel = NSTextField(labelWithString: "")
    private let copyBtn = NSButton(title: "复制图片", target: nil, action: nil)
    private let stashBtn = NSButton(title: "存入 Eaty", target: nil, action: nil)
    private let targetScreen: NSScreen?
    private var keyMonitor: Any?

    var onSaveToStash: ((Data, String) -> Bool)?
    var onSaveRecording: ((URL, String) -> Bool)?
    var onCopyImage: ((Data) -> Void)?
    var onClose: (() -> Void)?

    init(
        media: Media,
        initialCaption: String = "",
        screen: NSScreen? = nil
    ) {
        self.targetScreen = screen
        switch media {
        case .screenshot(let image):
            canvas = AnnotateCanvas(image: image)
            recordingURL = nil
        case .recording(let url):
            canvas = nil
            recordingURL = url
        }
        self.window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        build()
        if !initialCaption.isEmpty {
            note.string = initialCaption
        }
    }

    func show(playRecording: Bool = false) {
        window.center()
        if let vis = targetScreen?.visibleFrame {
            window.setFrameOrigin(
                NSPoint(
                    x: vis.midX - window.frame.width / 2,
                    y: vis.midY - window.frame.height / 2
                )
            )
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(note)
        NSApp.activate(ignoringOtherApps: true)
        installWindowKeyMonitor()
        if playRecording { playerView?.player?.play() }
    }

    private func installWindowKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.window else { return e }

            let mods = e.modifierFlags.intersection([.command, .control, .option])

            // Esc closes annotation window (unless IME has marked text)
            if e.keyCode == 53 && mods.isEmpty && !self.note.hasMarkedText() {
                self.window.performClose(nil)
                return nil
            }

            // The menu-bar app has no Edit menu to route standard text shortcuts.
            if mods == .command, self.window.firstResponder === self.note, !self.note.hasMarkedText() {
                let shifted = e.modifierFlags.contains(.shift)
                if self.note.handleEditShortcut(e.charactersIgnoringModifiers?.lowercased(), shifted: shifted) {
                    return nil
                }
            }
            guard let canvas = self.canvas else { return e }

            // Cmd+= / Cmd+- / Cmd+0 zoom controls
            if mods == .command {
                let ch = e.charactersIgnoringModifiers ?? ""
                if ch == "=" || ch == "+" {
                    canvas.changeZoom(1.25)
                    return nil
                }
                if ch == "-" {
                    canvas.changeZoom(0.8)
                    return nil
                }
                if ch == "0" {
                    canvas.resetZoom()
                    return nil
                }
            }

            // Cmd+Z undoes last annotation mark when not typing inside the note field
            if mods == .command && e.charactersIgnoringModifiers?.lowercased() == "z" {
                let typingInNote = self.window.firstResponder === self.note && !self.note.string.isEmpty
                if !typingInNote && !canvas.marks.isEmpty {
                    canvas.undo()
                    return nil
                }
            }

            return e
        }
    }

    // MARK: - Layout

    private func iconButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let b = NSButton(image: AnnotateUI.symbol(symbol) ?? NSImage(), target: self, action: action)
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.toolTip = tip
        b.contentTintColor = .labelColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 34).isActive = true
        b.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return b
    }

    private func buildToolbar() -> NSView {
        let barH: CGFloat = 46
        let seg = NSSegmentedControl(
            images: [
                AnnotateUI.symbol("rectangle"),
                AnnotateUI.symbol("arrow.up.right"),
                AnnotateUI.symbol("textformat")
            ].compactMap { $0 },
            trackingMode: .selectOne,
            target: self,
            action: #selector(toolChanged(_:))
        )
        seg.selectedSegment = 0
        seg.setToolTip("矩形（默认）", forSegment: 0)
        seg.setToolTip("箭头", forSegment: 1)
        seg.setToolTip("文字", forSegment: 2)
        seg.setWidth(44, forSegment: 0)
        seg.setWidth(44, forSegment: 1)
        seg.setWidth(44, forSegment: 2)
        seg.controlSize = .large
        if #available(macOS 26, *) { seg.borderShape = .capsule }

        let segBox = NSStackView(views: [seg])
        segBox.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        let actBox = NSStackView(views: [
            iconButton("minus.magnifyingglass", tip: "缩小", action: #selector(zoomOut)),
            iconButton("plus.magnifyingglass", tip: "放大（滚动浏览）", action: #selector(zoomIn)),
            iconButton("arrow.uturn.backward", tip: "撤销  ⌘Z", action: #selector(undo)),
            iconButton("trash", tip: "清除全部批注", action: #selector(clearAll))
        ])
        actBox.spacing = 2
        actBox.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        [segBox, actBox].forEach {
            $0.alignment = .centerY
            $0.layoutSubtreeIfNeeded()
        }

        let wA = segBox.fittingSize.width
        let wB = actBox.fittingSize.width
        segBox.frame = NSRect(x: 0, y: 0, width: wA, height: barH)
        actBox.frame = NSRect(x: 0, y: 0, width: wB, height: barH)

        let pillA = AnnotateUI.paper(segBox, radius: barH / 2)
        let pillB = AnnotateUI.paper(actBox, radius: barH / 2)
        let gap: CGFloat = 10
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: wA + gap + wB, height: barH))
        pillA.frame = NSRect(x: 0, y: 0, width: wA, height: barH)
        pillB.frame = NSRect(x: wA + gap, y: 0, width: wB, height: barH)
        holder.addSubview(pillA)
        holder.addSubview(pillB)

        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.widthAnchor.constraint(equalToConstant: wA + gap + wB).isActive = true
        holder.heightAnchor.constraint(equalToConstant: barH).isActive = true
        return holder
    }

    private func buildPanel(height: CGFloat) -> NSView {
        note.isRichText = false
        note.allowsUndo = true
        note.font = .systemFont(ofSize: 14)
        note.isAutomaticQuoteSubstitutionEnabled = false
        note.drawsBackground = false
        note.textColor = .labelColor
        note.insertionPointColor = .labelColor
        note.textContainerInset = NSSize(width: 2, height: 2)
        note.isVerticallyResizable = true
        note.isHorizontallyResizable = false
        note.autoresizingMask = [.width]
        note.textContainer?.widthTracksTextView = true

        let sv = NSScrollView()
        sv.documentView = note
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        sv.borderType = .noBorder
        sv.translatesAutoresizingMaskIntoConstraints = false

        let hair = NSBox()
        hair.boxType = .separator
        hair.translatesAutoresizingMaskIntoConstraints = false

        if recordingURL != nil {
            note.placeholder = "写下提示词，和视频一起存入 Eaty…"
            note.setAccessibilityLabel("录屏提示词")
            copyBtn.title = "复制视频"
            copyBtn.toolTip = "复制视频文件，保留当前提示词"
            hintLabel.stringValue = "Esc 关闭并保留原视频 · ⌘↵ 存入 Eaty"
        } else {
            hintLabel.stringValue = "Esc 取消 · ⌘↵ 存入 Eaty"
        }
        hintLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        copyBtn.target = self
        copyBtn.action = #selector(copyOnly)
        copyBtn.image = AnnotateUI.symbol("doc.on.doc", 13)
        copyBtn.imagePosition = .imageLeading
        copyBtn.bezelStyle = .rounded
        copyBtn.controlSize = .large
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        stashBtn.target = self
        stashBtn.action = #selector(saveToStash)
        stashBtn.keyEquivalent = "\r"
        stashBtn.keyEquivalentModifierMask = .command
        stashBtn.image = NSImage.eatyTemplate() ?? AnnotateUI.symbol("tray.and.arrow.down.fill", 13)
        stashBtn.imagePosition = .imageLeading
        stashBtn.toolTip = "存入 Eaty  ⌘↵"
        stashBtn.bezelColor = .labelColor
        stashBtn.bezelStyle = .rounded
        if #available(macOS 26, *) { stashBtn.tintProminence = .primary }
        stashBtn.controlSize = .large
        stashBtn.translatesAutoresizingMaskIntoConstraints = false

        let pc = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: height))
        [sv, hair, hintLabel, copyBtn, stashBtn].forEach { pc.addSubview($0) }

        let pad: CGFloat = 18
        NSLayoutConstraint.activate([
            sv.topAnchor.constraint(equalTo: pc.topAnchor, constant: 12),
            sv.leadingAnchor.constraint(equalTo: pc.leadingAnchor, constant: pad),
            sv.trailingAnchor.constraint(equalTo: pc.trailingAnchor, constant: -pad),
            sv.heightAnchor.constraint(equalToConstant: 58),

            hair.topAnchor.constraint(equalTo: sv.bottomAnchor, constant: 8),
            hair.leadingAnchor.constraint(equalTo: pc.leadingAnchor, constant: pad),
            hair.trailingAnchor.constraint(equalTo: pc.trailingAnchor, constant: -pad),

            hintLabel.leadingAnchor.constraint(equalTo: pc.leadingAnchor, constant: pad),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyBtn.leadingAnchor, constant: -12),
            hintLabel.centerYAnchor.constraint(equalTo: stashBtn.centerYAnchor),

            copyBtn.trailingAnchor.constraint(equalTo: stashBtn.leadingAnchor, constant: -8),
            copyBtn.centerYAnchor.constraint(equalTo: stashBtn.centerYAnchor),

            stashBtn.trailingAnchor.constraint(equalTo: pc.trailingAnchor, constant: -14),
            stashBtn.bottomAnchor.constraint(equalTo: pc.bottomAnchor, constant: -12)
        ])

        return pc
    }

    private func build() {
        let panelH: CGFloat = 132
        let toolbarTop: CGFloat = 8
        let barH: CGFloat = 46
        let m: CGFloat = 16
        let topInset = toolbarTop + barH + 12
        let bottomInset = m + panelH + 12

        let root = NSView()
        let scr = targetScreen ?? NSScreen.main
        let vis = scr?.visibleFrame.size ?? NSSize(width: 1400, height: 900)
        if let canvas {
            canvas.insets = NSEdgeInsets(top: topInset, left: 24, bottom: bottomInset, right: 24)
            canvas.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(canvas)
            let toolbar = buildToolbar()
            root.addSubview(toolbar)
            NSLayoutConstraint.activate([
                canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                canvas.topAnchor.constraint(equalTo: root.topAnchor),
                canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                toolbar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: toolbarTop)
            ])
            let px = scr?.backingScaleFactor ?? 2
            let w = min(max(canvas.iw * 1.5 / px + 48, 900), vis.width * 0.9)
            let fitH = min((w - 48) * canvas.ih / canvas.iw, canvas.ih * 1.5 / px)
            let h = min(max(fitH + topInset + bottomInset, 620), vis.height * 0.9)
            window.setContentSize(NSSize(width: w, height: h))
            window.title = "Eaty — 截图批注"
            window.titleVisibility = .hidden
        } else if let recordingURL {
            let video = AVPlayerView()
            video.controlsStyle = .inline
            video.showsFrameSteppingButtons = true
            video.player = AVPlayer(url: recordingURL)
            video.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(video)
            playerView = video
            NSLayoutConstraint.activate([
                video.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m),
                video.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m),
                video.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
                video.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -bottomInset)
            ])
            let w = min(820 + 2 * m, vis.width * 0.9)
            let h = min((w - 2 * m) * 9 / 16 + 40 + bottomInset, vis.height * 0.9)
            window.setContentSize(NSSize(width: w, height: h))
            window.title = "Eaty — 录屏预览"
        }

        let panel = AnnotateUI.paper(buildPanel(height: panelH), radius: 24)
        panel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panel)

        let fillW = panel.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -2 * m)
        fillW.priority = .init(750)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            panel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -m),
            panel.heightAnchor.constraint(equalToConstant: panelH),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 820),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: m),
            fillW
        ])

        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 720, height: 500)
        window.contentView = root
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        playerView?.player?.pause()
        playerView?.player = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        onClose?()
    }

    // MARK: - Actions

    @objc func zoomIn() { canvas?.changeZoom(1.25) }
    @objc func zoomOut() { canvas?.changeZoom(0.8) }
    @objc func toolChanged(_ s: NSSegmentedControl) { canvas?.tool = s.selectedSegment }
    @objc func undo() { canvas?.undo() }
    @objc func clearAll() { canvas?.clear() }

    @objc func copyOnly() {
        if let recordingURL {
            guard FileManager.default.isReadableFile(atPath: recordingURL.path) else {
                hintLabel.stringValue = "找不到视频文件"
                return
            }
            let board = NSPasteboard.general
            board.clearContents()
            hintLabel.stringValue = board.writeObjects([recordingURL as NSURL]) ? "已复制视频文件" : "复制失败"
            return
        }
        guard let png = canvas?.exportPNG() else { return }
        onCopyImage?(png)
        window.close()
    }

    @objc func saveToStash() {
        guard !note.hasMarkedText() else { return }
        let caption = note.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let recordingURL {
            guard onSaveRecording?(recordingURL, caption) == true else {
                hintLabel.stringValue = "存入失败，请检查视频文件后重试"
                return
            }
        } else {
            guard let png = canvas?.exportPNG(), onSaveToStash?(png, caption) == true else { return }
        }
        window.close()
    }
}
