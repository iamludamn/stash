import AppKit
import SwiftUI

@MainActor
final class ShortcutSettingsWindow: NSWindow {
    private let hotkeys: GlobalHotkeyManager

    init(hotkeys: GlobalHotkeyManager) {
        self.hotkeys = hotkeys
        let size = NSSize(width: 460, height: 544)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        title = "Eaty Settings"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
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
        if hotkeys.recordingAction != nil {
            hotkeys.recordKey(event)
            return true
        }
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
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
            return "Use ⌘, ⌃ or ⌥ with a key. Press Esc to cancel."
        }
        return "Click a shortcut to change it. Changes save automatically."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                EatyMark(blink: hotkeys.recordingAction == nil ? 0 : 0.85)
                    .frame(width: 37, height: 37)
                Text("Shortcuts")
                    .font(.custom("IowanOldStyle-Black", size: 26))
            }
            .padding(.bottom, 20)
            section("Anywhere", global: true)
            Divider().padding(.vertical, 15)
            section("In Eaty", global: false)
            Spacer(minLength: 8)
            Text(helpText)
                .font(.system(size: 12, weight: hotkeys.settingsMessage == nil ? .regular : .medium, design: .rounded))
                .foregroundStyle(hotkeys.settingsMessage == nil ? EatyInk.secondaryInk : EatyInk.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 30, alignment: .center)
        }
        .foregroundStyle(EatyInk.ink)
        .padding(.horizontal, 27)
        .padding(.top, 37)
        .padding(.bottom, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(EatyInk.panelBackground(scheme))
        .ignoresSafeArea()
        .tint(EatyInk.ink)
    }

    @ViewBuilder private func section(_ name: String, global: Bool) -> some View {
        Text(name)
            .font(.custom("IowanOldStyle-Bold", size: 16))
            .overlay(alignment: .bottom) {
                PenUnderline().fill(EatyInk.ink).frame(height: 2).offset(y: 3)
            }
            .padding(.bottom, 9)
        ForEach(HotkeyAction.allCases.filter { $0.isGlobal == global }) { action in
            let recording = hotkeys.recordingAction == action
            let key = hotkeys.shortcutLabel(for: action)
            HStack(spacing: 10) {
                Text(action.title).font(.system(size: 14, design: .rounded))
                Spacer()
                if hotkeys.hasSavedShortcut(for: action) {
                    Button {
                        hotkeys.restoreDefault(for: action)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(width: 24, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(EatyInk.secondaryInk)
                    .accessibilityLabel("Reset \(action.title) to \(action.defaultLabel)")
                    .help("Restore \(action.defaultLabel)")
                }
                Button {
                    if recording { hotkeys.cancelRecording() }
                    else { hotkeys.beginRecording(action) }
                } label: {
                    Text(recording ? "Press shortcut…" : key)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .frame(minWidth: 44)
                        .padding(.horizontal, 11)
                        .frame(height: 27)
                        .foregroundStyle(recording ? EatyInk.panelBackground(scheme) : EatyInk.ink)
                        .background(recording ? EatyInk.ink : EatyInk.panelBackground(scheme),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(EatyInk.ink, lineWidth: 1.2) }
                        .background { RoundedRectangle(cornerRadius: 8).fill(EatyInk.ink).offset(y: recording ? 0 : 1.5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "Cancel recording" : "Change \(action.title) shortcut")
                .accessibilityValue(recording ? "Recording" : key)
                .help(recording ? "Press Esc to cancel" : "Change \(action.title) shortcut")
            }
            .frame(height: 38)
        }
    }
}
