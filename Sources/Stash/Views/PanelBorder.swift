import SwiftUI

struct PanelBorder: ViewModifier {
    enum Style { case hairline, ink, dashed, softShadow, hardShadow }

    let shape: RoundedRectangle
    let style: Style
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pixelLength) private var pixelLength

    @ViewBuilder private var outline: some View {
        switch style {
        case .hairline:
            // The panel clip keeps just the inner pixel of this centered stroke.
            shape.stroke(EatyInk.ink.opacity(contrast == .increased ? 0.85 : 0.46),
                         lineWidth: 2 * pixelLength)
        case .ink:
            shape.strokeBorder(EatyInk.ink.opacity(0.9), lineWidth: 2)
        case .dashed:
            shape.strokeBorder(EatyInk.ink.opacity(0.68),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [5, 4]))
        case .softShadow:
            shape.strokeBorder(EatyInk.ink.opacity(0.26), lineWidth: 0.5)
        case .hardShadow:
            shape.strokeBorder(EatyInk.ink.opacity(0.9), lineWidth: 1.5)
        }
    }

    func body(content: Content) -> some View {
        let panel = content
            .overlay { outline.allowsHitTesting(false) }
            .clipShape(shape)

        // The transparent window needs room beyond the clipped panel for a shadow.
        switch style {
        case .softShadow:
            panel.shadow(color: .black.opacity(0.14), radius: 5, x: 0, y: 3)
        case .hardShadow:
            panel.shadow(color: EatyInk.ink.opacity(0.85), radius: 0, x: 2, y: 3)
        default:
            panel
        }
    }
}
