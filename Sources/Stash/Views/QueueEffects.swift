import AppKit
import SwiftUI

// Resolve positions in the coordinate system of each effect. No cached screen
// coordinates to invalidate when the panel moves, scrolls or changes size.
enum RowAnchor {}
enum PreviewAnchor {}

struct CardBounds<Kind>: PreferenceKey {
    static var defaultValue: [UUID: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct QueueBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .popover
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct QueueScrollView<Content: View>: View {
    let focus: UUID?
    @ViewBuilder let content: () -> Content
    @State private var fadedEdges: Edge.Set = []
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content()
                .backgroundPreferenceValue(CardBounds<RowAnchor>.self) { bounds in
                    GeometryReader { geometry in
                        if let focus, let anchor = bounds[focus] {
                            let rect = geometry[anchor]
                            FocusSurface()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .animation(focusAnimation, value: focus)
                        }
                    }
                }
                .padding(.horizontal, QueueLayout.horizontalInset)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .onGeometryChange(for: Edge.Set.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView) else { return [] }
                    var edges = Edge.Set()
                    if viewport.minY > 1 { edges.insert(.top) }
                    if viewport.maxY < proxy.size.height - 1 { edges.insert(.bottom) }
                    return edges
                } action: { fadedEdges = $0 }
        }
        .mask {
            VStack(spacing: 0) {
                if !reduceTransparency && fadedEdges.contains(.top) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 11)
                }
                Color.black
                if !reduceTransparency && fadedEdges.contains(.bottom) {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 11)
                }
            }
        }
    }

    private var focusAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.09)
    }
}

private struct FocusSurface: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointer: CGPoint?

    var body: some View {
        let shape = QueueLayout.rowShape
        let dark = scheme == .dark
        shape.fill(QueueLayout.surface(scheme))
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary, lineWidth: 1.5)
                } else if !reduceMotion, let pointer {
                    GeometryReader { proxy in
                        let center = UnitPoint(x: pointer.x / max(1, proxy.size.width),
                                               y: pointer.y / max(1, proxy.size.height))
                        shape.fill(RadialGradient(colors: [dark ? .white.opacity(0.085) : .accentColor.opacity(0.052), .clear],
                                                  center: center, startRadius: 0, endRadius: 128))
                    }
                }
            }
            .shadow(color: .black.opacity(dark ? 0.25 : 0.075), radius: 5, y: 2)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): pointer = point
                case .ended: pointer = nil
                }
            }
            .accessibilityHidden(true)
    }
}

// Only the duplicates travel to the copy confirmation. The actual cards and
// their selection remain in place, including on repeated copies.
struct CopyFlight: View {
    let trigger: Int
    let selection: [UUID: Int]
    let bounds: [UUID: Anchor<CGRect>]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let viewport = CGRect(origin: .zero, size: proxy.size)
            let visible = bounds.compactMap { id, anchor -> (Int, CGRect)? in
                guard let index = selection[id] else { return nil }
                let rect = proxy[anchor].intersection(viewport)
                return rect.isEmpty ? nil : (index, rect)
            }.sorted { $0.0 < $1.0 }.prefix(3)

            ForEach(Array(visible.enumerated()), id: \.element.0) { index, entry in
                let spread = CGFloat(index) - CGFloat(visible.count - 1) / 2
                let rect = entry.1
                HStack(spacing: 3) {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Capsule().frame(width: 13, height: 1.5)
                        Capsule().frame(width: 8, height: 1.5)
                    }
                    .foregroundStyle(.secondary)
                }
                .frame(width: 32, height: 18)
                .background(QueueLayout.surface(scheme), in: RoundedRectangle(cornerRadius: 5))
                .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { sheet, t in
                    sheet
                        .rotationEffect(.degrees(spread * 18 * t))
                        .scaleEffect(1 - 0.55 * t)
                        .position(x: rect.minX + 21 + (viewport.midX + spread * 8 - rect.minX - 21) * t * t,
                                  y: rect.midY + (viewport.height - 8 - rect.midY) * t)
                        .opacity(min(1, t * 8, (1 - t) * 5))
                } keyframes: { _ in
                    MoveKeyframe(0)
                    CubicKeyframe(1, duration: 0.4)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func cardBounds<Kind>(_ id: UUID, for type: Kind.Type) -> some View {
        anchorPreference(key: CardBounds<Kind>.self, value: .bounds) { [id: $0] }
    }
}

extension AnyTransition {
    static func preview(from source: CGRect?, in size: CGSize, reduced: Bool) -> AnyTransition {
        guard !reduced, let source, size.width > 0, size.height > 0 else { return .opacity }
        let zoom = AnyTransition.scale(scale: min(0.8, max(0.16, source.height / size.height)))
            .combined(with: .offset(x: source.midX - size.width / 2, y: source.midY - size.height / 2))
        return .asymmetric(insertion: zoom, removal: zoom.combined(with: .opacity).animation(.easeIn(duration: 0.16)))
    }
}
