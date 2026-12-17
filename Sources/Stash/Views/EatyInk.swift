import SwiftUI

enum EatyInk {
    static let heading = Font.custom("IowanOldStyle-Black", size: 20)

    // Opaque, neutral surfaces shared by SwiftUI and the AppKit annotation controls.
    static let lightPage = NSColor(white: 0.945, alpha: 1)
    static let darkPage = NSColor(white: 0.11, alpha: 1)
    static let lightPaper = NSColor(white: 0.985, alpha: 1)
    static let darkPaper = NSColor(white: 0.20, alpha: 1)

    static let ink = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? lightPage : darkPage
    })
    static let secondaryInk = ink.opacity(0.72)

    // The panel canvas is independent of the paper, checkmarks and mascot.
    static func panelBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? page(scheme) : Color(white: 252.0 / 255)
    }

    static func page(_ scheme: ColorScheme) -> Color {
        Color(nsColor: scheme == .dark ? darkPage : lightPage)
    }

    static func paper(_ scheme: ColorScheme) -> Color {
        Color(nsColor: scheme == .dark ? darkPaper : lightPaper)
    }
}

/// The app icon without its tile. Keep the eyes and folded note independent so
/// the same drawing works at rest, during a capture and on the way back out.
struct EatyMark: View, Animatable {
    @Environment(\.colorScheme) private var scheme
    var note: CGFloat = 1
    var blink: CGFloat = 0

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(note, blink) }
        set { (note, blink) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 100
            context.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 100 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let ink = GraphicsContext.Shading.color(scheme == .dark ? .white : .black)
            let paper = GraphicsContext.Shading.color(EatyInk.page(scheme))

            let body = Path { p in
                p.move(to: CGPoint(x: 22, y: 8))
                p.addCurve(to: CGPoint(x: 77, y: 5), control1: CGPoint(x: 35, y: 6), control2: CGPoint(x: 63, y: 4))
                p.addQuadCurve(to: CGPoint(x: 94, y: 22), control: CGPoint(x: 92, y: 6))
                p.addQuadCurve(to: CGPoint(x: 98, y: 65), control: CGPoint(x: 98, y: 51))
                p.addQuadCurve(to: CGPoint(x: 79, y: 86), control: CGPoint(x: 99, y: 85))
                p.addQuadCurve(to: CGPoint(x: 23, y: 88), control: CGPoint(x: 56, y: 88))
                p.addQuadCurve(to: CGPoint(x: 3, y: 70), control: CGPoint(x: 5, y: 89))
                p.addQuadCurve(to: CGPoint(x: 3, y: 30), control: CGPoint(x: 1, y: 55))
                p.addQuadCurve(to: CGPoint(x: 22, y: 8), control: CGPoint(x: 4, y: 10))
                p.closeSubpath()
            }
            context.fill(body, with: ink)
            for center in [CGPoint(x: 34, y: 31), CGPoint(x: 67, y: 36)] {
                var eye = context
                eye.translateBy(x: center.x, y: center.y)
                eye.rotate(by: .degrees(13))
                let h = 6.5 - blink * 5
                eye.fill(Path(ellipseIn: CGRect(x: -4.8, y: -h, width: 9.6, height: h * 2)), with: paper)
            }
            let smile = Path { p in
                p.move(to: CGPoint(x: 25, y: 51))
                p.addCurve(to: CGPoint(x: 74, y: 51), control1: CGPoint(x: 35, y: 59), control2: CGPoint(x: 61, y: 59))
            }
            context.stroke(smile, with: paper, style: StrokeStyle(lineWidth: 4, lineCap: .round))

            guard note > 0 else { return }
            context.translateBy(x: 57, y: 60)
            context.rotate(by: .degrees(-18))
            context.scaleBy(x: 1, y: note)
            let slip = Path { p in
                p.move(to: CGPoint(x: -18, y: 0))
                p.addLine(to: CGPoint(x: 18, y: 0))
                p.addLine(to: CGPoint(x: 18, y: 22))
                p.addLine(to: CGPoint(x: 8, y: 32))
                p.addLine(to: CGPoint(x: -18, y: 32))
                p.closeSubpath()
                p.move(to: CGPoint(x: 7, y: 31))
                p.addLine(to: CGPoint(x: 8, y: 22))
                p.addLine(to: CGPoint(x: 17, y: 22))
                p.move(to: CGPoint(x: -9, y: 10))
                p.addLine(to: CGPoint(x: 7, y: 9))
                p.move(to: CGPoint(x: -10, y: 17))
                p.addLine(to: CGPoint(x: 11, y: 16))
            }
            context.fill(slip, with: paper)
            context.stroke(slip, with: ink, style: StrokeStyle(lineWidth: 2.9, lineCap: .round, lineJoin: .round))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct PenUnderline: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        return Path { path in
            path.move(to: CGPoint(x: 0, y: h * 0.65))
            path.addQuadCurve(to: CGPoint(x: w, y: h * 0.28), control: CGPoint(x: w * 0.54, y: -h * 0.4))
            path.addQuadCurve(to: CGPoint(x: 1, y: h), control: CGPoint(x: w * 0.6, y: h * 0.35))
            path.closeSubpath()
        }
    }
}

/// Round badges indicate selection. Square checkboxes mark completion.
struct InkCheck: View {
    let checked: Bool
    var number: Int?
    var isTask = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isTask ? 4 : 8, style: .circular)
        ZStack {
            if checked || number != nil {
                shape.fill(EatyInk.ink)
                Group {
                    if let number {
                        Text(String(number))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .padding(1)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .heavy))
                    }
                }
                .foregroundStyle(EatyInk.page(scheme))
            } else {
                shape.strokeBorder(EatyInk.ink.opacity(0.55), lineWidth: 1.35)
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct CaptureKeys: View {
    @Environment(\.colorScheme) private var scheme
    let label: String

    var body: some View {
        HStack(spacing: 7) {
            if label == HotkeyAction.smartCapture.defaultLabel {
                Text("Tap")
                cap("Left Shift")
                Text("+")
                cap("Right Shift")
            } else {
                cap(label)
            }
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private func cap(_ text: String) -> some View {
        Text(text)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                shape.fill(EatyInk.paper(scheme))
                    .overlay { shape.strokeBorder(EatyInk.ink, lineWidth: 1) }
                    .shadow(color: EatyInk.ink, radius: 0, y: 1.5)
            }
    }
}

struct RecordingHint: View {
    @State private var progress: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(.white.opacity(0.35), lineWidth: 2)
                Circle().trim(from: 0, to: progress)
                    .stroke(.white, lineWidth: 2).rotationEffect(.degrees(-90))
                Circle().fill(.red).padding(4)
            }
            .frame(width: 17, height: 17)
            Text("Hold to record").font(.system(size: 13, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(EatyInk.page(.dark), in: Capsule())
        .padding(8)
        .onAppear {
            withAnimation(.linear(duration: ShiftChord.holdDuration - ShiftChord.tapLimit)) {
                progress = 1
            }
        }
    }
}

struct CaptureHUD: View {
    enum Event { case capture, paste, message }
    let text: String
    let event: Event
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    @State private var blink: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            if event != .message {
                EatyMark(note: reduceMotion ? 1 : (event == .capture ? 1 - progress : progress), blink: blink)
                    .frame(width: 25, height: 25)
                    .rotationEffect(.degrees((event == .capture ? -9 : 9) * blink))
                    .scaleEffect(1 + blink * 0.09)
                    .task(id: event) {
                        guard !reduceMotion else { return }
                        progress = 0
                        blink = 0
                        do {
                            try await Task.sleep(for: .milliseconds(120))
                            withAnimation(.easeInOut(duration: 0.31)) { progress = 1 }
                            try await Task.sleep(for: .milliseconds(180))
                            withAnimation(.easeIn(duration: 0.09)) { blink = 1 }
                            try await Task.sleep(for: .milliseconds(90))
                            withAnimation(.easeOut(duration: 0.12)) { blink = 0 }
                        } catch { return }
                    }
            }
            Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(EatyInk.page(.light))
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(EatyInk.page(.dark), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(.white.opacity(0.33), lineWidth: 1)
        }
        .padding(8)
    }
}

extension NSImage {
    static func eatyTemplate() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "EatyTemplate", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = "Eaty"
        return image
    }
}
