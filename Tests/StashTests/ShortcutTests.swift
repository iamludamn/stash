import AppKit
import Carbon.HIToolbox
import Testing
@testable import Stash

@MainActor
struct ShortcutTests {
    private func withShortcuts(_ body: (GlobalHotkeyManager, UserDefaults) throws -> Void) rethrows {
        let name = "Eaty.Shortcuts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(GlobalHotkeyManager(defaults: defaults), defaults)
    }

    private func key(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = [],
                     type: NSEvent.EventType = .keyDown, repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: repeated, keyCode: UInt16(code))!
    }

    @Test func recordingPersistsAndResetOnlyAffectsOneAction() {
        withShortcuts { manager, defaults in
            let edit = key(kVK_ANSI_K, "K", [.command, .shift])
            let actions = key(kVK_ANSI_J, "j", [.command])
            manager.beginRecording(.edit)
            manager.recordKey(edit)
            manager.beginRecording(.actions)
            manager.recordKey(actions)
            let loaded = GlobalHotkeyManager(defaults: defaults)
            #expect(loaded.matches(edit, .edit))
            #expect(loaded.matches(actions, .actions))
            #expect(!loaded.matches(key(kVK_ANSI_K, "k", [.command]), .actions))
            #expect(loaded.shortcutLabel(for: .edit) == "⇧⌘K")
            let item = StashActionItem(id: "note.edit", title: "Edit", systemImage: "pencil")
            #expect(item.shortcut(using: loaded) == "⇧⌘K")
            loaded.restoreDefault(for: .edit)
            #expect(item.shortcut(using: loaded) == "⌘E")
            #expect(!loaded.hasSavedShortcut(for: .edit))
            #expect(GlobalHotkeyManager(defaults: defaults).matches(actions, .actions))
            #expect(loaded.shortcutLabel(for: .smartCapture) == "Left Shift + Right Shift")
            #expect(loaded.shortcutLabel(for: .togglePanel) == "Right Shift × 2")
        }
    }

    @Test func conflictsAndCancelledRecordingPreserveTheExistingBinding() {
        withShortcuts { manager, _ in
            let custom = key(kVK_ANSI_R, "r", [.control, .option])
            manager.beginRecording(.delete)
            manager.recordKey(custom)
            for action in [HotkeyAction.actions, .togglePanel] {
                manager.beginRecording(action)
                manager.recordKey(custom)
                #expect(manager.recordingAction == action)
                #expect(manager.settingsMessage?.contains("Delete") == true)
                manager.cancelRecording()
            }
            manager.beginRecording(.delete)
            for invalid in [key(kVK_Delete, ""), key(kVK_ANSI_C, "c", .command),
                            key(kVK_ANSI_Comma, ",", .command), key(kVK_ANSI_E, "e", .command)] {
                manager.recordKey(invalid)
                #expect(manager.settingsMessage != nil)
                #expect(manager.matches(custom, .delete))
            }
            manager.recordKey(key(kVK_Escape, ""))
            #expect(manager.recordingAction == nil)
            #expect(manager.settingsMessage == nil)
            #expect(manager.matches(custom, .delete))
        }
    }

    @Test func holdEndsOnMainKeyOrRequiredModifierRelease() throws {
        try withShortcuts { manager, _ in
            let space = try #require(manager.shortcut(for: .preview))
            #expect(space.matches(key(kVK_Space, " ")))
            #expect(space.released(by: key(kVK_Space, " ", .shift, type: .keyUp)))
            manager.beginRecording(.preview)
            manager.recordKey(key(kVK_ANSI_P, "p", .option, repeated: true))
            #expect(manager.recordingAction == .preview)
            manager.recordKey(key(kVK_ANSI_P, "p", .option))
            let preview = try #require(manager.shortcut(for: .preview))
            #expect(!preview.matches(key(kVK_Space, " ")))
            #expect(!preview.released(by: key(kVK_UpArrow, "", .option, type: .keyUp)))
            #expect(preview.released(by: key(kVK_Option, "", [], type: .flagsChanged)))
            #expect(preview.released(by: key(kVK_ANSI_P, "p", [], type: .keyUp)))
        }
    }
}
