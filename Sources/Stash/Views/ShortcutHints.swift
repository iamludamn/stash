import SwiftUI

extension StashActionItem {
    var shortcut: String? {
        switch id {
        case "note.copy": "⌘C"
        case "note.edit", "todo.edit": "⌘E"
        case "note.delete", "todo.delete": "⌘⌫"
        case "todo.toggleDone": "↩"
        default: nil
        }
    }
}

struct ShortcutHints: View {
    let store: StashStore
    let inComposer: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.previewNoteID != nil {
                if store.orderedVisibleNoteIDs.count > 1 { row("Browse cards", "↑  ↓") }
                row("Close preview", "Space / Esc")
            } else {
                if inComposer {
                    row("Focus page tabs", "Tab")
                } else {
                    listHints
                }
                row(store.panelPage == .stash ? "Go to Shelf" : "Go to Eaty",
                    store.panelPage == .stash ? "⌘2" : "⌘1")
                row("Actions", "⌘K")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: 234)
        .background(QueueLayout.surface(scheme), in: QueueLayout.rowShape)
        .overlay { QueueLayout.rowShape.strokeBorder(EatyInk.ink, lineWidth: 1.25) }
        .compositingGroup()
        .shadow(color: EatyInk.ink, radius: 0, x: 1, y: 2)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var listHints: some View {
        if store.panelPage == .stash {
            if store.keyboardFocusedNoteID != nil {
                row("Preview", "Space")
                row("Toggle selection", "⌘↩")
            }
            if !store.visibleNotes.isEmpty { row("Select all", "⌘A") }
        }
        ForEach(store.currentActionPaletteItems(targetAppName: store.pasteTargetName)) { item in
            if let shortcut = item.shortcut {
                let count = store.selectedNoteIDs.count
                if item.id == "note.delete" && count > 1 {
                    row("Delete \(count) cards", shortcut)
                } else {
                    row(item.title, shortcut)
                }
            }
        }
        if store.hasExtendedSelection { row("Clear multi-selection", "Esc") }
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
