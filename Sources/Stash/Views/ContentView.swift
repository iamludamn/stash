import AppKit
import SwiftUI

private enum QueueLayout {
    static let horizontalInset: CGFloat = 12
    static let rowSpacing: CGFloat = 8
}

private enum StashScrollTarget {
    case end
}

struct ContentView: View {
    @Bindable var store: StashStore
    var captureShortcutLabel: () -> String
    var onRequestTypingFocus: () -> Void
    var onRequestPanelFocus: () -> Void
    var onInsertNote: (UUID) -> Void
    var onExecuteActionItem: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fadingNotes: Set<UUID> = []
    @State private var isComposerFocused: Bool = false
    @State private var composerHeight: CGFloat = 20
    @State private var isTodoComposerFocused: Bool = false
    @State private var todoComposerHeight: CGFloat = 20
    @State private var inlineEditDraft: String = ""
    @State private var todoEditDraft: String = ""

    private func isCompleting(_ note: StashNote) -> Bool {
        note.isDone && store.completingNotes[note.id] == note.updatedAt
    }

    private var displayedNotes: [StashNote] {
        store.document.notes.filter {
            store.showCompleted || !$0.isDone || isCompleting($0)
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
                pageTabs
                ZStack {
                    stashPage
                        .opacity(store.panelPage == .stash ? 1 : 0)
                        .allowsHitTesting(store.panelPage == .stash)
                        .accessibilityHidden(store.panelPage != .stash)
                    shelfPage
                        .opacity(store.panelPage == .shelf ? 1 : 0)
                        .allowsHitTesting(store.panelPage == .shelf)
                        .accessibilityHidden(store.panelPage != .shelf)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: store.panelPage)
            }
            .allowsHitTesting(store.previewNoteID == nil)
            .accessibilityHidden(store.previewNoteID != nil)

            if let id = store.previewNoteID, let note = store.note(for: id) {
                CardPreview(note: note, imageURL: store.imageURL(for: note), onClose: store.closePreview)
            } else if store.isActionPaletteOpen {
                actionPaletteOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
            }
        }
        .onChange(of: store.completingNotes) { before, after in
            for (id, date) in after where before[id] != date {
                animateCompletion(id, updatedAt: date)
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

    // MARK: - Stash and Shelf Pages

    private var stashPage: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(displayedNotes) { note in
                            let completion = isCompleting(note)
                            let isFading = completion && (reduceMotion || fadingNotes.contains(note.id))
                            CompletingRowLayout(progress: isFading && !reduceMotion ? 1 : 0) {
                                NoteCardView(
                                    note: note,
                                    imageURL: store.imageURL(for: note),
                                    isSelected: store.selectedNoteIDs.contains(note.id),
                                    isKeyboardFocused: store.keyboardFocusedNoteID == note.id,
                                    isExpanded: store.expandedNoteIDs.contains(note.id),
                                    isEditing: store.editingNoteID == note.id,
                                    isCompleting: completion,
                                    editDraft: $inlineEditDraft,
                                    onSelect: { flags in
                                        onRequestPanelFocus()
                                        store.selectNote(note.id, additive: true, range: flags.contains(.shift))
                                    },
                                    onInsert: { onInsertNote(note.id) },
                                    onPreview: {
                                        onRequestPanelFocus()
                                        store.showPreview(note.id)
                                    },
                                    onCommitEdit: {
                                        store.updateNote(id: note.id, content: inlineEditDraft)
                                        store.editingNoteID = nil
                                    },
                                    onCancelEdit: {
                                        store.editingNoteID = nil
                                    }
                                )
                                .padding(.bottom, QueueLayout.rowSpacing)
                                .opacity(isFading ? 0 : 1)
                                .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.30), value: isFading)
                            }
                            .clipped()
                            .animation(.easeInOut(duration: 0.12).delay(0.18), value: isFading && !reduceMotion)
                            .allowsHitTesting(!completion)
                            .accessibilityHidden(completion)
                            .transition(.identity)
                            .id(note.id)
                        }
                        if displayedNotes.isEmpty {
                            emptyState
                                .padding(.bottom, QueueLayout.rowSpacing)
                                .transition(.opacity)
                        }
                        Color.clear
                            .frame(height: 8)
                            .contentShape(Rectangle())
                            .onTapGesture { store.clearSelection() }
                            .id(StashScrollTarget.end)
                    }
                    .padding(.horizontal, QueueLayout.horizontalInset)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                }
                .onChange(of: store.stashScrollToEndRequestID, initial: true) { _, _ in
                    proxy.scrollTo(StashScrollTarget.end, anchor: .bottom)
                }
                .onChange(of: store.document.notes.count) { before, after in
                    guard after > before, store.previewNoteID == nil else { return }
                    if let lastID = store.orderedVisibleNoteIDs.last {
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: store.keyboardFocusedNoteID) { _, newID in
                    if let id = newID {
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo(id)
                        }
                    }
                }
            }
            if store.statusBanner != nil {
                statusMessage
            } else if store.editingNoteID == nil {
                actionHints
            }
            composerCard(
                text: $store.composerText,
                isFocused: $isComposerFocused,
                height: $composerHeight,
                placeholder: "Add a note or a prompt",
                focusTrigger: store.composerFocusRequestID,
                onFocus: { store.composerFocusRequestID += 1 },
                onSubmit: { _ = store.submitComposer() }
            )
        }
    }

    private var shelfPage: some View {
        VStack(spacing: 0) {
            if store.visibleTodos.isEmpty {
                Text("Shelf is empty")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                Spacer(minLength: 0)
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
                        .padding(.horizontal, QueueLayout.horizontalInset)
                        .padding(.top, 6)
                        .padding(.bottom, 4)
                    }
                    .onChange(of: store.keyboardFocusedTodoID) { _, newID in
                        if let id = newID {
                            withAnimation(.easeOut(duration: 0.14)) {
                                todoProxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }

            statusMessage
            composerCard(
                text: $store.todoComposerText,
                isFocused: $isTodoComposerFocused,
                height: $todoComposerHeight,
                placeholder: "Add to Shelf…",
                focusTrigger: store.todoFocusRequestID,
                onFocus: { store.todoFocusRequestID += 1 },
                onSubmit: { _ = store.submitTodoComposer() }
            )
        }
    }

    private var pageTabs: some View {
        let tabWidth: CGFloat = 64

        return HStack(spacing: 0) {
            pageTab("Stash", page: .stash)
                .frame(width: tabWidth)
            pageTab("Shelf", page: .shelf)
                .frame(width: tabWidth)
        }
        .overlay(alignment: .bottomLeading) {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: tabWidth - 16, height: 2)
                .offset(x: 8 + (store.panelPage == .shelf ? tabWidth : 0))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.panelPage)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if store.panelPage == .stash && store.editingNoteID == nil {
                Button {
                    onRequestPanelFocus()
                    store.showRecentlyRemoved()
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Recently Removed")
                .help("Restore recently removed cards")
            } else if store.panelPage == .shelf && store.completedTodoCount > 0 {
                Button("Clear done") { _ = store.clearCompletedTodos() }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, QueueLayout.horizontalInset)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private func pageTab(_ title: String, page: StashStore.PanelPage) -> some View {
        let isSelected = store.panelPage == page
        return Button {
            onRequestPanelFocus()
            store.showPage(page)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isSelected ? Color.primary : .secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var actionHints: some View {
        let count = store.selectedNoteIDs.count
        let focus = store.keyboardFocusedNoteID
        let single = count > 1 || (count == 1 && focus != store.selectedNoteIDs.first)
        let quantity = single ? " 1" : ""
        let insert = store.pasteTargetName.map { "Paste\(quantity) to \($0) & remove" } ?? "Copy\(quantity) & keep"
        return VStack(spacing: 4) {
            if let focus {
                HStack {
                    Button { onInsertNote(focus) } label: {
                        Text("↩  \(insert)").lineLimit(1).truncationMode(.middle)
                    }
                    .help("Focused card only · \(insert)")
                    Spacer(minLength: 6)
                    if single {
                        Text("\(count) selected").fontWeight(.semibold).fixedSize()
                    }
                }
            }
            HStack(spacing: 8) {
                if let focus {
                    Button("Space  Preview") { store.showPreview(focus) }
                    if count > 0 {
                        Spacer(minLength: 0)
                        Button(count > 1 ? "⌘C  Copy \(count)" : "⌘C  Copy") {
                            store.copyNotes(asList: false)
                        }
                    }
                } else if store.isPageHeaderFocused {
                    Text("↓  Browse    ⇥  Write")
                } else if !displayedNotes.isEmpty && store.composerText.isEmpty {
                    Text("↑  Latest card")
                } else {
                    Text("↩  Save    ⇧↩  New line")
                }
                Spacer(minLength: 0)
                Button("⌘K  Actions") {
                    onRequestPanelFocus()
                    store.toggleActionPalette()
                }
            }
            .foregroundStyle(.primary.opacity(0.78))
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
    }

    @ViewBuilder private var statusMessage: some View {
        if let banner = store.statusBanner {
            Text(banner)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
                .transition(.opacity)
        }
    }

    // MARK: - Raycast-Style Contextual ⌘K Action Palette Overlay

    private var actionPaletteOverlay: some View {
        let items = store.currentActionPaletteItems(targetAppName: store.pasteTargetName)
        let removed = store.removedNotes
        let activeIdx = min(max(store.actionPaletteIndex, 0), max(items.count - 1, 0))

        return ZStack(alignment: .bottomTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.closeActionPalette()
                    }
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(store.actionPaletteHeaderTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 3)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                let isHighlighted = index == activeIdx
                                Button {
                                    onExecuteActionItem(item.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        if let removed, let url = store.imageURL(for: removed[index]),
                                           let image = NSImage(contentsOf: url) {
                                            Image(nsImage: image).resizable().scaledToFit().frame(width: 24, height: 22)
                                        } else {
                                            Image(systemName: item.systemImage)
                                                .font(.system(size: 12, weight: .medium))
                                                .frame(width: 16)
                                        }
                                        Text(item.title)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                            .help(item.title)
                                        Spacer(minLength: 0)
                                    }
                                    .foregroundStyle(item.isDestructive ? Color.red : Color.primary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 26)
                                    .background {
                                        if isHighlighted {
                                            RoundedRectangle(cornerRadius: 5)
                                                .fill(Color.accentColor.opacity(0.16))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(index)
                            }
                        }
                    }
                    .frame(height: min(208, CGFloat(items.count) * 26))
                    .onChange(of: activeIdx) { _, index in proxy.scrollTo(index) }
                }
            }
            .padding(6)
            .frame(width: removed == nil ? 224 : 264, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.22), radius: 12, y: 5)
            .padding(.trailing, 12)
            .padding(.bottom, (store.panelPage == .stash ? composerHeight : todoComposerHeight) + 34)
        }
    }

    // MARK: - Bottom Composer Card (Compact Single-Line, Auto-Grows on Multi-Line)

    private func composerCard(
        text: Binding<String>,
        isFocused: Binding<Bool>,
        height: Binding<CGFloat>,
        placeholder: String,
        focusTrigger: Int,
        onFocus: @escaping () -> Void,
        onSubmit: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 15, height: 15)
                .padding(.top, 2.5)
                .accessibilityHidden(true)

            ComposerTextView(
                text: text,
                isFocused: isFocused,
                contentHeight: height,
                placeholder: placeholder,
                focusTrigger: focusTrigger,
                onSubmit: onSubmit
            )
            .frame(height: height.wrappedValue)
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
                    isFocused.wrappedValue
                        ? Color.accentColor.opacity(0.85)
                        : Color.primary.opacity(0.08),
                    lineWidth: isFocused.wrappedValue ? 1.75 : 0.75
                )
        )
        .shadow(
            color: isFocused.wrappedValue ? Color.accentColor.opacity(0.16) : .clear,
            radius: 3,
            y: 0
        )
        .simultaneousGesture(TapGesture().onEnded {
            store.clearSelection()
            store.closeActionPalette()
            onRequestTypingFocus()
            onFocus()
        })
        .padding(.horizontal, QueueLayout.horizontalInset)
        .padding(.top, 4)
        .padding(.bottom, 12)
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

    private func animateCompletion(_ id: UUID, updatedAt: Date) {
        fadingNotes.remove(id)
        let useReducedMotion = reduceMotion
        Task { @MainActor in
            if !useReducedMotion {
                try await Task.sleep(for: .milliseconds(350))
                guard store.completingNotes[id] == updatedAt else { return }
                fadingNotes.insert(id)
            }
            try await Task.sleep(for: .milliseconds(useReducedMotion ? 120 : 300))
            guard store.completingNotes[id] == updatedAt else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                store.completingNotes[id] = nil
                _ = fadingNotes.remove(id)
            }
        }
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
    var isSelected = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                        if isSelected {
                            shape.fill(Color.accentColor.opacity(colorScheme == .dark ? 0.19 : 0.09))
                        } else if isShelf {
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
    let isKeyboardFocused: Bool
    let isExpanded: Bool
    let isEditing: Bool
    let isCompleting: Bool
    @Binding var editDraft: String
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onInsert: () -> Void
    let onPreview: () -> Void
    let onCommitEdit: () -> Void
    let onCancelEdit: () -> Void

    @FocusState private var inlineFocused: Bool
    @State private var visibleHeight: CGFloat = 0
    @State private var measuredHeight: CGFloat = 0

    private var showsCompletedStyle: Bool { note.isDone && !isCompleting }

    var body: some View {
        Group {
            if isEditing {
                cardContent
            } else {
                Button {
                    let flags = NSApp.currentEvent?.modifierFlags ?? []
                    if flags.contains(.command) || flags.contains(.shift) {
                        onSelect(flags)
                    } else {
                        onInsert()
                    }
                } label: {
                    cardContent
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Pastes and removes this card, or copies and keeps it if there is no input")
            }
        }
        .overlay(alignment: .topLeading) {
            Button {
                onSelect(NSApp.currentEvent?.modifierFlags ?? [])
            } label: {
                let isChecked = isSelected || isCompleting
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect card" : "Select card")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .padding(.leading, 6)
            .padding(.top, 7)
            .disabled(isEditing)
        }
        .overlay(alignment: .topLeading) {
            if !isEditing && (imageURL != nil || measuredHeight > visibleHeight + 1) {
                Button(action: onPreview) {
                    Image(systemName: "eye")
                        .font(.system(size: 12))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Preview (Space)")
                .accessibilityLabel("Preview card")
                .padding(.leading, 6)
                .padding(.top, 32)
            }
        }
    }

    private var cardContent: some View {
        HStack(alignment: .top, spacing: 10) {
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
                        let text = Text(MarkdownHelper.attributedString(for: note.content))
                            .font(.system(size: 13))
                            .lineSpacing(2.5)
                        text
                            .foregroundStyle(showsCompletedStyle ? .secondary : .primary)
                            .strikethrough(showsCompletedStyle, color: .secondary)
                            .lineLimit(isExpanded ? nil : 3)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                            .background {
                                // A fourth line detects clipping without laying out a whole long draft.
                                text.lineLimit(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight = $0 }
                            }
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
                .frame(maxWidth: .infinity, minHeight: imageURL == nil ? nil : 38, alignment: .leading)
            }
        }
        .padding(.leading, 22)
        .modifier(QueueCardSurface(isFocused: isKeyboardFocused, isDone: showsCompletedStyle, isSelected: isSelected))
    }
}

private struct CardPreview: View {
    let note: StashNote
    let imageURL: URL?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left").frame(width: 22, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close preview")
                Text("Preview").fontWeight(.semibold)
                Spacer()
                Text("Space / Esc").foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
            .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let imageURL, let image = NSImage(contentsOf: imageURL) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else if note.imagePath != nil {
                        Label("Screenshot unavailable", systemImage: "photo").foregroundStyle(.secondary)
                    }
                    if !note.content.isEmpty {
                        Text(note.content)
                            .font(.system(size: 15))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            HStack {
                if let source = note.sourceApp { Text(source).lineLimit(1) }
                Spacer()
                Text(note.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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
