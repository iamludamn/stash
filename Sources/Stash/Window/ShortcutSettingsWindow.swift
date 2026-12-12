import AppKit
import SwiftUI

@MainActor
final class ShortcutSettingsWindow: NSWindow {
    private let hotkeys: GlobalHotkeyManager

    init(hotkeys: GlobalHotkeyManager) {
        self.hotkeys = hotkeys
        let size = NSSize(width: 480, height: 224)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "Eaty Settings"
        level = .floating
        isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: ShortcutSettingsView(hotkeys: hotkeys))
        controller.sizingOptions = []
        contentViewController = controller
        setContentSize(size)
        center()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, hotkeys.recordingAction != nil {
            hotkeys.recordKey(event)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hotkeys.recordingAction != nil else { return super.performKeyEquivalent(with: event) }
        hotkeys.recordKey(event)
        return true
    }

    override func resignKey() {
        if hotkeys.recordingAction != nil { hotkeys.cancelRecording() }
        super.resignKey()
    }
}

private struct ShortcutSettingsView: View {
    let hotkeys: GlobalHotkeyManager
    @Environment(\.colorScheme) private var scheme

    private var helpText: String {
        if let message = hotkeys.settingsMessage { return message }
        if hotkeys.recordingAction != nil {
            return "Press a key combination with ⌘, ⌃, or ⌥. Esc cancels."
        }
        return "Changes take effect immediately."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                EatyMark().frame(width: 31, height: 31)
                Text("Keyboard Shortcuts").font(EatyInk.heading)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(HotkeyAction.allCases) { action in
                    GridRow {
                        Text(action.title)
                            .frame(minWidth: 120, alignment: .leading)
                        Button {
                            hotkeys.beginRecording(action)
                        } label: {
                            Text(hotkeys.recordingAction == action
                                 ? "Press shortcut…"
                                 : hotkeys.shortcutLabel(for: action))
                                .frame(minWidth: 132)
                        }
                        .accessibilityLabel("Change \(action.title) shortcut")
                        .accessibilityValue(hotkeys.shortcutLabel(for: action))
                        Button("Use Default") {
                            hotkeys.restoreDefault(for: action)
                        }
                        .disabled(!hotkeys.hasSavedShortcut(for: action))
                    }
                }
            }

            Text(helpText)
                .font(.callout)
                .foregroundStyle(hotkeys.settingsMessage == nil ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .tint(EatyInk.ink)
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(EatyInk.page(scheme))
    }
}
