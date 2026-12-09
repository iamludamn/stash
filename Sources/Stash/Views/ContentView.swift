import AppKit
import SwiftUI

private enum QueueLayout {
    static let horizontalInset: CGFloat = 12
    static let rowSpacing: CGFloat = 8
}

struct ContentView: View {
    @Bindable var store: StashStore
    var targetAppNameProvider: () -> String
    var captureShortcutLabel: () -> String
    var onRequestTypingFocus: () -> Void
    var onRequestPanelFocus: () -> Void
    var onPopSingleNote: (UUID) -> Void
    var onPopAndInsertNotes: (UUID?) -> Void
    var onInsertNotesKeepOpen: (UUID?, Bool) -> Void
    var onAnnotateNote: (StashNote) -> Void
    var onEditInNewWindow: (StashNote) -> Void
    var onExecuteActionItem: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completingNotes: [UUID: CompletionAnimation] = [:]
    @State private var isComposerFocused: Bool = false
    @State private var composerHeight: CGFloat = 20
    @State private var isTodoComposerFocused: Bool = false
    @State private var todoComposerHeight: CGFloat = 19
    @State private var inlineEditDraft: String = ""
    @State private var todoEditDraft: String = ""

    private struct CompletionAnimation {
        let id = UUID()
        let updatedAt: Date
        var isFading: Bool
    }

    private func completionAnimation(for note: StashNote) -> CompletionAnimation? {
        guard note.isDone, let animation = completingNotes[note.id],
              animation.updatedAt == note.updatedAt else { return nil }
        return animation
    }

    private var displayedNotes: [StashNote] {
        store.document.notes.filter {
            store.showCompleted || !$0.isDone || completionAnimation(for: $0) != nil
        }
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                .overlay(
                    (colorScheme == .dark
                        ? Color.black.opacity(0.28)
                        : Color.white.opacity(0.42))
                )

            VStack(spacing: 0) {
                todoDrawer
                    .padding(.horizontal, QueueLayout.horizontalInset)
                    .padding(.top, 12)
                    .padding(.bottom, 6)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayedNotes) { note in
                                let completion = completionAnimation(for: note)
                                let isFading = completion?.isFading == true
                                CompletingRowLayout(progress: isFading && !reduceMotion ? 1 : 0) {
                                    NoteCardView(
                                        note: note,
                                        imageURL: store.imageURL(for: note),
                                        isSelected: store.selectedNoteIDs.contains(note.id) || store.keyboardFocusedNoteID == note.id,
                                        isExpanded: store.expandedNoteIDs.contains(note.id),
                                        isEditing: store.editingNoteID == note.id,
                                        isCompleting: completion != nil,
                                        selectedCount: visibleSelectionCount(for: note.id),
                                        targetAppName: targetAppNameProvider(),
                                        editDraft: $inlineEditDraft,
                                        onSelect: { flags in
                                            let additive = flags.contains(.command)
                                            let range = flags.contains(.shift)
                                            if !additive && !range {
                                                onPopSingleNote(note.id)
                                            } else {
                                                store.selectNote(note.id, additive: additive, range: range)
                                            }
                                        },
                                        onInsert: {
                                            onPopAndInsertNotes(note.id)
                                        },
                                        onInsertAndMarkDone: {
                                            onInsertNotesKeepOpen(note.id, true)
                                        },
                                        onToggleDone: {
                                            toggleCompletion(of: note)
                                        },
                                        onCopy: {
                                            store.copyNotes(asList: false, fallbackID: note.id)
                                        },
                                        onCopyAsList: {
                                            store.copyNotes(asList: true, fallbackID: note.id)
                                        },
                                        onCopyImage: {
                                            if let data = store.imageData(for: note) {
                                                store.copyImageData(data)
                                            }
                                        },
                                        onAnnotate: {
                                            onAnnotateNote(note)
                                        },
                                        onToggleExpand: {
                                            store.toggleExpand(note.id)
                                        },
                                        onStartEdit: {
                                            inlineEditDraft = note.content
                                            store.editingNoteID = note.id
                                        },
                                        onCommitEdit: {
                                            store.updateNote(id: note.id, content: inlineEditDraft)
                                            store.editingNoteID = nil
                                        },
                                        onCancelEdit: {
                                            store.editingNoteID = nil
                                        },
                                        onEditInNewWindow: {
                                            onEditInNewWindow(note)
                                        },
                                        onMerge: {
                                            store.mergeNotes(fallbackID: note.id)
                                        },
                                        onMoveToTodo: {
                                            _ = store.moveNoteToTodo(note.id)
                                        },
                                        onDelete: {
                                            if store.deleteNotes(targetIDs(for: note.id)) { onRequestPanelFocus() }
                                        }
                                    )
                                    .padding(.bottom, QueueLayout.rowSpacing)
                                    .opacity(isFading ? 0 : 1)
                                    .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.30), value: isFading)
                                }
                                .clipped()
                                .animation(.easeInOut(duration: 0.12).delay(0.18), value: isFading && !reduceMotion)
                                .allowsHitTesting(completion == nil)
                                .accessibilityHidden(completion != nil)
                                .transition(.identity)
                                .id(note.id)
                            }
                            if displayedNotes.isEmpty {
                                emptyState
                                    .padding(.bottom, QueueLayout.rowSpacing)
                                    .transition(.opacity)
                            }
                        }
                        .padding(.horizontal, QueueLayout.horizontalInset)
                        .padding(.top, 6)
                        .padding(.bottom, 4)
                    }
                    .onChange(of: store.document.notes.count) { _, _ in
                        if let lastID = store.orderedVisibleNoteIDs.last {
                            withAnimation(.easeOut(duration: 0.18)) {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: store.keyboardFocusedNoteID) { _, newID in
                        if let id = newID {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    store.clearSelection()
                    store.editingNoteID = nil
                }

                if let banner = store.statusBanner {
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                        .transition(.opacity)
                }

                composerCard
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
            }

            if store.isActionPaletteOpen {
                actionPaletteOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
            }
        }
        .onChange(of: store.editingNoteID) { _, newID in
            if let id = newID, let note = store.note(for: id) {
                inlineEditDraft = note.content
            }
        }
        .onChange(of: store.editingTodoID) { _, newID in
            if let id = newID, let todo = store.document.todos.first(where: { $0.id == id }) {
                todoEditDraft = todo.title
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    colorScheme == .dark
                        ? Color.white.opacity(0.14)
                        : Color.black.opacity(0.1),
                    lineWidth: 0.75
                )
        )
    }

    // MARK: - Collapsible Top Shelf Drawer (Longer-Term Tasks, Collapsed by Default)

    private var todoDrawer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    store.closeActionPalette()
                    onRequestTypingFocus()
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.toggleTodoExpanded(focusInputWhenOpening: true)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: store.isTodoExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 10)
                        Text("Shelf")
                            .font(.system(size: 12, weight: .semibold))
                        if store.pendingTodoCount > 0 {
                            Text("\(store.pendingTodoCount)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(store.isTodoHeaderFocused ? Color.accentColor : Color.primary)
                    .padding(.leading, 12)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(store.isTodoExpanded ? "Expanded" : "Collapsed")

                if store.isTodoExpanded && store.completedTodoCount > 0 {
                    Button {
                        _ = store.clearCompletedTodos()
                    } label: {
                        Text("Clear done")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 12)
                }
            }

            if store.isTodoExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    if store.visibleTodos.isEmpty {
                        Text("Shelf is empty")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                    } else {
                        ScrollViewReader { todoProxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: QueueLayout.rowSpacing) {
                                    ForEach(store.visibleTodos) { todo in
                                        TodoRowView(
                                            todo: todo,
                                            isFocused: store.keyboardFocusedTodoID == todo.id,
                                            isEditing: store.editingTodoID == todo.id,
                                            editDraft: $todoEditDraft,
                                            onToggleDone: {
                                                store.toggleTodoDone(todo.id)
                                                onRequestPanelFocus()
                                            },
                                            onStartEdit: {
                                                todoEditDraft = todo.title
                                                store.editingTodoID = todo.id
                                            },
                                            onCommitEdit: {
                                                store.updateTodo(id: todo.id, title: todoEditDraft)
                                                store.editingTodoID = nil
                                            },
                                            onCancelEdit: {
                                                store.editingTodoID = nil
                                            },
                                            onCopy: {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(todo.title, forType: .string)
                                                store.flashStatus("Copied")
                                            },
                                            onMoveToStash: {
                                                _ = store.moveTodoToStash(todo.id)
                                            },
                                            onDelete: {
                                                if store.deleteTodo(todo.id) { onRequestPanelFocus() }
                                            }
                                        )
                                        .id(todo.id)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .frame(maxHeight: 190)
                            .onChange(of: store.keyboardFocusedTodoID) { _, newID in
                                if let id = newID {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        todoProxy.scrollTo(id, anchor: .center)
                                    }
                                }
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)

                        ComposerTextView(
                            text: $store.todoComposerText,
                            isFocused: $isTodoComposerFocused,
                            contentHeight: $todoComposerHeight,
                            placeholder: "Add to Shelf…",
                            focusTrigger: store.todoFocusRequestID,
                            minHeight: 19,
                            maxHeight: 54,
                            role: .shelf,
                            onSubmit: {
                                _ = store.submitTodoComposer()
                            }
                        )
                        .frame(height: todoComposerHeight)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(alignment: .bottom) {
                        if isTodoComposerFocused {
                            Rectangle()
                                .fill(Color.accentColor.opacity(0.6))
                                .frame(height: 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        store.keyboardFocusedNoteID = nil
                        store.keyboardFocusedTodoID = nil
                        store.isTodoHeaderFocused = false
                        store.closeActionPalette()
                        onRequestTypingFocus()
                        store.todoFocusRequestID += 1
                    })
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: - Raycast-Style Contextual ⌘K Action Palette Overlay

    private var actionPaletteOverlay: some View {
        let items = store.currentActionPaletteItems(targetAppName: targetAppNameProvider())
        let activeIdx = min(max(store.actionPaletteIndex, 0), max(items.count - 1, 0))

        return ZStack(alignment: .bottom) {
            Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.closeActionPalette()
                    }
                }

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(store.actionPaletteHeaderTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("⌘K · Esc")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 9)
                .padding(.bottom, 6)

                Divider()
                    .opacity(0.35)

                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        let isHighlighted = idx == activeIdx
                        Button {
                            onExecuteActionItem(item.id)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(
                                        item.isDestructive
                                            ? Color.red
                                            : (isHighlighted ? Color.accentColor : Color.secondary)
                                    )
                                    .frame(width: 16)

                                Text(item.title)
                                    .font(.system(size: 12.5, weight: isHighlighted ? .medium : .regular))
                                    .foregroundStyle(item.isDestructive ? Color.red : Color.primary)
                                    .lineLimit(1)

                                Spacer()

                                if let hint = item.shortcutHint {
                                    Text(hint)
                                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isHighlighted
                                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                            : Color.clear
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color(nsColor: .windowBackgroundColor).opacity(0.95)
                            : Color.white.opacity(0.96)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.22), radius: 18, y: 6)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Bottom Composer Card (Compact Single-Line, Auto-Grows on Multi-Line)

    private var composerCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Circle()
                .stroke(Color.secondary.opacity(0.45), lineWidth: 1.25)
                .frame(width: 15, height: 15)
                .padding(.top, 2.5)

            ComposerTextView(
                text: $store.composerText,
                isFocused: $isComposerFocused,
                contentHeight: $composerHeight,
                placeholder: "Add a note or a prompt",
                focusTrigger: store.composerFocusRequestID,
                minHeight: 20,
                maxHeight: 84,
                onSubmit: {
                    store.submitComposer()
                }
            )
            .frame(height: composerHeight)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.11)
                        : Color.white.opacity(0.88)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    isComposerFocused
                        ? Color.accentColor.opacity(0.85)
                        : Color.primary.opacity(0.08),
                    lineWidth: isComposerFocused ? 1.75 : 0.75
                )
        )
        .shadow(
            color: isComposerFocused ? Color.accentColor.opacity(0.16) : .clear,
            radius: 3,
            y: 0
        )
        .simultaneousGesture(TapGesture().onEnded {
            store.keyboardFocusedNoteID = nil
            store.keyboardFocusedTodoID = nil
            store.isTodoHeaderFocused = false
            store.closeActionPalette()
            onRequestTypingFocus()
            store.composerFocusRequestID += 1
        })
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Text("Stash is empty")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("\(captureShortcutLabel()) 捕获选中文本 / 草稿 / 截图")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func toggleCompletion(of note: StashNote) {
        store.toggleSingleDone(note.id)
        guard let completedNote = store.note(for: note.id), completedNote.isDone != note.isDone else { return }
        onRequestPanelFocus()
        guard completedNote.isDone, !store.showCompleted else { return }

        let useReducedMotion = reduceMotion
        let animation = CompletionAnimation(updatedAt: completedNote.updatedAt, isFading: useReducedMotion)
        completingNotes[note.id] = animation
        Task { @MainActor in
            if !useReducedMotion {
                try await Task.sleep(for: .milliseconds(350))
                guard completingNotes[note.id]?.id == animation.id else { return }
                completingNotes[note.id]?.isFading = true
            }
            try await Task.sleep(for: .milliseconds(useReducedMotion ? 120 : 300))
            guard completingNotes[note.id]?.id == animation.id else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                completingNotes[note.id] = nil
            }
        }
    }

    private func visibleSelectionCount(for noteID: UUID) -> Int {
        let visibleIDs = Set(store.visibleNotes.map(\.id))
        let visibleSelection = store.selectedNoteIDs.intersection(visibleIDs)
        if visibleSelection.contains(noteID) {
            return visibleSelection.count
        }
        return 1
    }

    private func targetIDs(for noteID: UUID) -> Set<UUID> {
        let visibleIDs = Set(store.visibleNotes.map(\.id))
        let visibleSelection = store.selectedNoteIDs.intersection(visibleIDs)
        if visibleSelection.contains(noteID) && visibleSelection.count > 1 {
            return visibleSelection
        }
        return [noteID]
    }
}

// MARK: - Elevated Rounded Note Card

private struct CompletingRowLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        let size = card.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * (1 - progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

private struct QueueCardSurface: ViewModifier {
    let isFocused: Bool
    let isDone: Bool
    var isShelf = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let neutral = colorScheme == .dark
            ? Color.white.opacity(isDone ? 0.05 : 0.09)
            : Color.white.opacity(isDone ? 0.55 : 0.88)

        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background {
                shape.fill(neutral)
                    .overlay {
                        if isShelf {
                            shape.fill(Color.indigo.opacity(isDone ? 0.04 : 0.08))
                        }
                    }
            }
            .overlay {
                shape.strokeBorder(
                    isFocused ? Color.accentColor : Color.primary.opacity(0.06),
                    lineWidth: isFocused ? 2 : 0.5
                )
                .allowsHitTesting(false)
            }
    }
}

private struct NoteCardView: View {
    let note: StashNote
    let imageURL: URL?
    let isSelected: Bool
    let isExpanded: Bool
    let isEditing: Bool
    let isCompleting: Bool
    let selectedCount: Int
    let targetAppName: String
    @Binding var editDraft: String

    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onInsert: () -> Void
    let onInsertAndMarkDone: () -> Void
    let onToggleDone: () -> Void
    let onCopy: () -> Void
    let onCopyAsList: () -> Void
    let onCopyImage: () -> Void
    let onAnnotate: () -> Void
    let onToggleExpand: () -> Void
    let onStartEdit: () -> Void
    let onCommitEdit: () -> Void
    let onCancelEdit: () -> Void
    let onEditInNewWindow: () -> Void
    let onMerge: () -> Void
    let onMoveToTodo: () -> Void
    let onDelete: () -> Void

    @FocusState private var inlineFocused: Bool

    private var showsCompletedStyle: Bool { note.isDone && !isCompleting }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CompletionButton(isDone: note.isDone, size: 16, action: onToggleDone)

            if isEditing {
                TextField("", text: $editDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineSpacing(2.5)
                    .focused($inlineFocused)
                    .onSubmit {
                        onCommitEdit()
                    }
                    .onExitCommand {
                        onCancelEdit()
                    }
                    .onAppear {
                        inlineFocused = true
                    }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if !note.content.isEmpty {
                        Text(MarkdownHelper.attributedString(for: note.content))
                            .font(.system(size: 13))
                            .lineSpacing(2.5)
                            .foregroundStyle(showsCompletedStyle ? .secondary : .primary)
                            .strikethrough(showsCompletedStyle, color: .secondary)
                            .lineLimit(isExpanded ? nil : 3)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let imageURL, let nsImage = NSImage(contentsOf: imageURL) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: isExpanded ? 260 : 116, alignment: .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )
                            .opacity(showsCompletedStyle ? 0.55 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .modifier(QueueCardSurface(isFocused: isSelected, isDone: showsCompletedStyle))
        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .onTapGesture(count: 2) {
            onStartEdit()
        }
        .onTapGesture(count: 1) {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            onSelect(flags)
        }
        .contextMenu {
            Button("Pop & Insert into \(targetAppName)") { onInsert() }
            Button("Insert & Keep Open") { onInsertAndMarkDone() }

            Divider()

            Button("Copy") { onCopy() }
            Button("Copy as List") { onCopyAsList() }

            if imageURL != nil {
                Button("Copy Image") { onCopyImage() }
                Button("Annotate…") { onAnnotate() }
            }

            Divider()

            Button(note.isDone ? "Mark as Undone" : "Mark as Done") {
                onToggleDone()
            }

            Button(isExpanded ? "Collapse" : "Expand") {
                onToggleExpand()
            }
            .disabled(imageURL == nil && note.content.count < 85 && !note.content.contains("\n"))

            Divider()

            Button("Edit") { onStartEdit() }
            Button("Edit in New Window") { onEditInNewWindow() }

            Button("Merge Notes") { onMerge() }
                .disabled(selectedCount < 2)

            Button("Move to Shelf") { onMoveToTodo() }

            Divider()

            Button("Delete", role: .destructive) {
                onDelete()
            }
        }
    }
}

private struct CompletionButton: View {
    let isDone: Bool
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.65), lineWidth: 1.2)
                Circle()
                    .fill(Color.secondary.opacity(0.7))
                    .opacity(isDone ? 1 : 0)
                Image(systemName: "checkmark")
                    .font(.system(size: size == 16 ? 9 : 8, weight: .bold))
                    .foregroundStyle(.white)
                    .opacity(isDone ? 1 : 0)
            }
            .frame(width: size, height: size)
            .contentShape(Circle().inset(by: -4))
            .animation(.easeOut(duration: 0.15), value: isDone)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isDone ? "Mark as undone" : "Mark as done")
        .padding(.top, 2)
    }
}

// MARK: - Longer-Term Todo Row

private struct TodoRowView: View {
    let todo: StashTodo
    let isFocused: Bool
    let isEditing: Bool
    @Binding var editDraft: String

    let onToggleDone: () -> Void
    let onStartEdit: () -> Void
    let onCommitEdit: () -> Void
    let onCancelEdit: () -> Void
    let onCopy: () -> Void
    let onMoveToStash: () -> Void
    let onDelete: () -> Void

    @FocusState private var inlineFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CompletionButton(isDone: todo.isDone, size: 16, action: onToggleDone)

            if isEditing {
                TextField("", text: $editDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineSpacing(2.5)
                    .focused($inlineFocused)
                    .onSubmit {
                        onCommitEdit()
                    }
                    .onExitCommand {
                        onCancelEdit()
                    }
                    .onAppear {
                        inlineFocused = true
                    }
            } else {
                Text(MarkdownHelper.attributedString(for: todo.title))
                    .font(.system(size: 13))
                    .lineSpacing(2.5)
                    .foregroundStyle(todo.isDone ? .secondary : .primary)
                    .strikethrough(todo.isDone, color: .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        onStartEdit()
                    }
            }
        }
        .modifier(QueueCardSurface(isFocused: isFocused, isDone: todo.isDone, isShelf: true))
        .contextMenu {
            Button("Move to Stash") { onMoveToStash() }
            Button("Copy") { onCopy() }
            Divider()
            Button(todo.isDone ? "Mark as Undone" : "Mark as Done") {
                onToggleDone()
            }
            Button("Edit") { onStartEdit() }
            Divider()
            Button("Delete", role: .destructive) { onDelete() }
        }
    }
}
