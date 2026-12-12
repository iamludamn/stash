import AppKit
import SwiftUI

/// The list keeps keyboard focus so it receives the preview key release even when the image covers it.
final class ImagePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    static func imageRect(for size: CGSize, in screen: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, !screen.isEmpty else { return .zero }
        let scale = min(screen.width * 0.82 / size.width, screen.height * 0.76 / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: screen.midX - width / 2, y: screen.midY - height / 2,
                      width: width, height: height)
    }

    func present(image: NSImage, caption: String, on screen: NSScreen, above owner: NSPanel) {
        let rect = Self.imageRect(for: image.size, in: screen.frame)
        let preview = ImagePreview(image: image, size: rect.size, caption: caption)
        let host = NSHostingView(rootView: preview)
        let size = host.fittingSize
        // Leave the caption below the image without shifting the image off center.
        let frame = NSRect(x: rect.midX - size.width / 2,
                           y: rect.maxY + ImagePreview.inset - size.height,
                           width: size.width, height: size.height)
        level = owner.level
        contentView = host
        setFrame(frame.integral, display: true)
        order(.above, relativeTo: owner.windowNumber)
    }
}

private struct ImagePreview: View {
    static let inset: CGFloat = 10
    @Environment(\.colorScheme) private var scheme
    let image: NSImage
    let size: CGSize
    let caption: String

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size.width, height: size.height)
            if !caption.isEmpty {
                let text = Text(caption)
                    .font(.system(size: 15, design: .rounded))
                    .foregroundStyle(EatyInk.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    text.fixedSize(horizontal: false, vertical: true)
                    ScrollView { text }
                }
                .frame(maxHeight: 58)
                .frame(width: size.width)
            }
        }
        .padding(Self.inset)
        .background(EatyInk.panelBackground(scheme))
        .modifier(PanelBorder(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), style: .ink))
    }
}
