import SwiftUI

extension PanelPage {
    var openAction: HotkeyAction { self == .stash ? .later : .keep }
}

extension StashActionItem {
    @MainActor func shortcut(using hotkeys: GlobalHotkeyManager) -> String? {
        switch id {
        case "note.copy": "⌘C"
        case "note.edit", "todo.edit": hotkeys.shortcutLabel(for: .edit)
        case "note.delete", "todo.delete": hotkeys.shortcutLabel(for: .delete)
        case "panel.settings": "⌘,"
        case "todo.toggleDone": "↩"
        default: nil
        }
    }
}

struct ShortcutHints: View {
    let store: StashStore
    let hotkeys: GlobalHotkeyManager
    let inComposer: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.previewNoteID != nil {
                if store.orderedVisibleNoteIDs.count > 1 { row("Browse cards", "↑  ↓") }
                row("Close preview", "Release \(hotkeys.shortcutLabel(for: .preview))")
            } else {
                if inComposer {
                    if store.editTargetID != nil { row("Edit last item", hotkeys.shortcutLabel(for: .edit)) }
                    row("Focus page tabs", "Tab")
                } else {
                    listHints
                }
                row("Go to \(store.panelPage.other.title)", hotkeys.shortcutLabel(for: store.panelPage.other.openAction))
                row("Actions", hotkeys.shortcutLabel(for: .actions))
                row("Settings", "⌘,")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: 234)
        .background(EatyInk.paper(scheme), in: QueueLayout.rowShape)
        .overlay { QueueLayout.rowShape.strokeBorder(EatyInk.ink, lineWidth: 1.25) }
        .compositingGroup()
        .shadow(color: EatyInk.ink, radius: 0, x: 1, y: 2)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var listHints: some View {
        if store.panelPage == .stash {
            if store.keyboardFocusedNoteID != nil {
                row("Preview", "Hold \(hotkeys.shortcutLabel(for: .preview))")
                row("Toggle selection", "⌘↩")
            }
            if !store.visibleNotes.isEmpty { row("Select all", "⌘A") }
        }
        ForEach(store.currentActionPaletteItems(targetAppName: store.pasteTargetName)) { item in
            if item.id != "panel.settings", let shortcut = item.shortcut(using: hotkeys) {
                let count = store.selectedNoteIDs.count
                if item.id == "note.delete" && count > 1 {
                    row("Delete \(count) cards", shortcut)
                } else {
                    row(item.title, shortcut)
                }
            }
        }
        if !store.selectedNoteIDs.isEmpty { row("Clear checks", "Esc") }
        if store.canUndo { row("Undo", "⌘Z") }
    }

    private func row(_ title: String, _ key: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(key).fontWeight(.medium).foregroundStyle(.secondary)
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
        .frame(height: 25)
    }
}
