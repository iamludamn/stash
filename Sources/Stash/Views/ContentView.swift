import AppKit
import SwiftUI

enum QueueLayout {
    static let horizontalInset: CGFloat = 12
    static let rowSpacing: CGFloat = 3
    static let rowShape = RoundedRectangle(cornerRadius: 17, style: .continuous)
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
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pageIndicator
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
        let panelShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
            EatyInk.panelBackground(colorScheme)

            VStack(spacing: 0) {
                pageTabs
                GeometryReader { panel in
                    ZStack {
                        stashPage(width: panel.size.width)
                            .opacity(store.panelPage == .stash ? 1 : 0)
                            .allowsHitTesting(store.panelPage == .stash)
                            .accessibilityHidden(store.panelPage != .stash)
                        shelfPage(width: panel.size.width)
                            .opacity(store.panelPage == .shelf ? 1 : 0)
                            .allowsHitTesting(store.panelPage == .shelf)
                            .accessibilityHidden(store.panelPage != .shelf)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: store.panelPage)
                }
            }
            .blur(radius: store.previewNoteID == nil || reduceMotion ? 0 : 4)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.previewNoteID)
            .allowsHitTesting(store.previewNoteID == nil)
            .accessibilityHidden(store.previewNoteID != nil)

            if store.isActionPaletteOpen {
                actionPaletteOverlay
                    .transition(.opacity)
            }
        }
        .overlayPreferenceValue(CardBounds<PreviewAnchor>.self) { bounds in
            GeometryReader { proxy in
                ZStack {
                    if let id = store.previewNoteID, let note = store.note(for: id) {
                        CardPreview(note: note, imageURL: store.imageURL(for: note),
                                    order: store.orderedVisibleNoteIDs, onClose: store.closePreview)
                            .clipShape(panelShape)
                            .transition(.preview(from: bounds[id].map { proxy[$0] }, in: proxy.size, reduced: reduceMotion))
                    }
                }
                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.04), value: store.previewNoteID != nil)
            }
            .allowsHitTesting(store.previewNoteID != nil)
        }
        .overlay {
            if store.isShowingShortcutHints && !store.isActionPaletteOpen
                && store.editingNoteID == nil && store.editingTodoID == nil {
                ZStack {
                    Color.black.opacity(0.10)
                    ShortcutHints(store: store, inComposer: store.panelPage == .stash ? isComposerFocused : isTodoComposerFocused)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: store.isShowingShortcutHints)
        .onChange(of: store.selectedNoteIDs) { before, after in
            if after.count > 1 && after.count > before.count { haptic() }
        }
        .onChange(of: store.actionFeedbackID) { haptic() }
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
        .overlay {
            // Clip the centered stroke with the panel so one pixel stays inside the same curve.
            panelShape
                .stroke(EatyInk.ink.opacity(contrast == .increased ? 0.85 : 0.46), lineWidth: 2 * pixelLength)
                .allowsHitTesting(false)
        }
        .clipShape(panelShape)
        .tint(EatyInk.ink)
    }

    // MARK: - Clips and Tasks

    private func haptic() {
        guard !reduceMotion else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private var rowTransition: AnyTransition {
        let exit: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94))
        return .asymmetric(insertion: arrival, removal: exit)
    }

    private var arrival: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 38)).combined(with: .scale(scale: 0.94, anchor: .bottom))
    }

    private func stashPage(width: CGFloat) -> some View {
        let numbers = store.selectionNumbers
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                QueueScrollView(focus: store.editingNoteID ?? store.keyboardFocusedNoteID) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(displayedNotes) { note in
                            let completion = isCompleting(note)
                            let isFading = completion && (reduceMotion || fadingNotes.contains(note.id))
                            CompletingRowLayout(progress: isFading && !reduceMotion ? 1 : 0) {
                                NoteCardView(
                                    note: note,
                                    imageURL: store.imageURL(for: note),
                                    isSelected: store.selectedNoteIDs.contains(note.id),
                                    selectionNumber: numbers[note.id],
                                    isFocused: (store.editingNoteID ?? store.keyboardFocusedNoteID) == note.id,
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
                            // Clip collapsing rows without cutting off the focused row’s shadow.
                            .clipShape(Rectangle().inset(by: completion ? 0 : -QueueLayout.horizontalInset))
                            .animation(.easeInOut(duration: 0.12).delay(0.18), value: isFading && !reduceMotion)
                            .allowsHitTesting(!completion)
                            .accessibilityHidden(completion)
                            .transition(rowTransition)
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
                    .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.06), value: store.document.notes.count)
                }
                .overlayPreferenceValue(CardBounds<RowAnchor>.self) { bounds in
                    if !reduceMotion && !numbers.isEmpty {
                        CopyFlight(trigger: store.copyFeedbackID, selection: numbers, bounds: bounds)
                    }
                }
                .offset(x: store.panelPage == .stash || reduceMotion ? 0 : -width)
                .onChange(of: store.stashScrollToEndRequestID, initial: true) { _, _ in
                    proxy.scrollTo(StashScrollTarget.end, anchor: .bottom)
                }
                .onChange(of: store.document.notes.count) { before, after in
                    guard after > before, store.previewNoteID == nil else { return }
                    if let lastID = store.orderedVisibleNoteIDs.last {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: store.keyboardFocusedNoteID) { _, newID in
                    if let id = newID {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            proxy.scrollTo(id)
                        }
                    }
                }
            }
            if store.statusBanner != nil {
                statusMessage
            } else if let focus = store.keyboardFocusedNoteID, store.editingNoteID == nil {
                cardActions(for: focus)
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

    private func shelfPage(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            if store.visibleTodos.isEmpty {
                emptyShelf
                    .offset(x: store.panelPage == .shelf || reduceMotion ? 0 : width)
            } else {
                ScrollViewReader { todoProxy in
                    QueueScrollView(focus: store.editingTodoID ?? store.keyboardFocusedTodoID) {
                        LazyVStack(alignment: .leading, spacing: QueueLayout.rowSpacing) {
                            ForEach(store.visibleTodos) { todo in
                                TodoRowView(
                                    todo: todo,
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
                                .transition(rowTransition)
                                .id(todo.id)
                            }
                        }
                        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.06), value: store.visibleTodos.count)
                    }
                    .offset(x: store.panelPage == .shelf || reduceMotion ? 0 : width)
                    .onChange(of: store.keyboardFocusedTodoID) { _, newID in
                        if let id = newID {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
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
                placeholder: "Add a task…",
                focusTrigger: store.todoFocusRequestID,
                onFocus: { store.todoFocusRequestID += 1 },
                onSubmit: { _ = store.submitTodoComposer() }
            )
        }
    }

    private var pageTabs: some View {
        HStack(spacing: 8) {
            pageTab(.stash)
            pageTab(.shelf)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.panelPage)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Button {
                onRequestPanelFocus()
                store.showPage(.stash)
            } label: {
                EatyMark()
                    .frame(width: 18, height: 18)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Eaty, open Clips")
            .help("Eaty · Open Clips")
        }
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
                .foregroundStyle(EatyInk.secondaryInk)
                .accessibilityLabel("Recently Removed")
                .help("Restore recently removed cards")
            } else if store.panelPage == .shelf && store.completedTodoCount > 0 {
                Button("Clear done") { _ = store.clearCompletedTodos() }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(EatyInk.secondaryInk)
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 7)
        .padding(.bottom, 4)
    }

    private func pageTab(_ page: StashStore.PanelPage) -> some View {
        let isSelected = store.panelPage == page
        return Button {
            onRequestPanelFocus()
            store.showPage(page)
        } label: {
            Text(page.title)
                .font(.custom("IowanOldStyle-Bold", size: 15))
                .foregroundStyle(isSelected ? EatyInk.ink : EatyInk.secondaryInk)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        PenUnderline().fill(EatyInk.ink)
                            .frame(height: 3)
                            .matchedGeometryEffect(id: "underline", in: pageIndicator)
                            .offset(y: 4)
                    }
                }
                .frame(width: 56, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("\(page.title) (\(page.shortcut))")
    }

    private func cardActions(for focus: UUID) -> some View {
        let count = store.selectedNoteIDs.count
        let separateSelection = store.hasExtendedSelection
        let quantity = separateSelection ? " 1" : ""
        let action = store.pasteTargetName.map { "Paste\(quantity) to \($0)" } ?? "Copy\(quantity) & keep"
        let detail = store.pasteTargetName.map { "Paste the focused card to \($0) and remove it from Clips" }
            ?? "Copy the focused card and keep it in Clips"

        return HStack(spacing: 12) {
            Button { onInsertNote(focus) } label: {
                ViewThatFits(in: .horizontal) {
                    Text("↩  \(action)").fixedSize()
                    Text(store.pasteTargetName == nil ? "↩  Copy\(quantity)" : "↩  Paste\(quantity)")
                }
            }
            .accessibilityLabel(detail)
            .help(detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if separateSelection {
                Button("⌘C  Copy \(count)") { store.copyNotes(asList: false) }
                    .fixedSize()
                    .help("Copy the selected cards")
            }
            Button("⌘K") {
                onRequestPanelFocus()
                store.toggleActionPalette()
            }
            .fixedSize()
            .accessibilityLabel("Actions")
            .help("Actions (⌘K)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(EatyInk.secondaryInk)
        .lineLimit(1)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    @ViewBuilder private var statusMessage: some View {
        if let banner = store.statusBanner {
            Text(banner)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(EatyInk.secondaryInk)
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
                    .font(.custom("IowanOldStyle-Bold", size: 14))
                    .foregroundStyle(EatyInk.secondaryInk)
                    .padding(.horizontal, 8)
                    .padding(.top, 3)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                let isHighlighted = index == activeIdx
                                Button(role: item.isDestructive ? .destructive : nil) {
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
                                            .font(.system(size: 12, weight: item.isDestructive ? .semibold : .regular))
                                            .lineLimit(1)
                                            .help(item.title)
                                        Spacer(minLength: 0)
                                        if let shortcut = item.shortcut {
                                            Text(shortcut)
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundStyle(EatyInk.secondaryInk)
                                                .fixedSize()
                                        }
                                    }
                                    .foregroundStyle(EatyInk.ink)
                                    .padding(.horizontal, 8)
                                    .frame(height: 26)
                                    .background {
                                        if isHighlighted {
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(EatyInk.ink.opacity(0.12))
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
            .background(EatyInk.paper(colorScheme), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(EatyInk.ink, lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
            .compositingGroup()
            .shadow(color: EatyInk.ink, radius: 0, x: 1, y: 2)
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
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        let active = isFocused.wrappedValue
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(active ? EatyInk.ink : .secondary)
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
        .padding(.horizontal, 13)
        .padding(.vertical, 9.5)
        .background(EatyInk.paper(colorScheme), in: shape)
        .overlay {
            shape.strokeBorder(EatyInk.ink.opacity(active ? 0.85 : 0.26), lineWidth: active ? 1.45 : 1)
                .allowsHitTesting(false)
        }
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
        VStack(spacing: 10) {
            EatyMark(note: 0)
                .rotationEffect(.degrees(-7))
                .frame(width: 58, height: 58)
                .overlay(alignment: .topTrailing) {
                    Path { p in
                        p.move(to: CGPoint(x: 1, y: 8))
                        p.addLine(to: CGPoint(x: 4, y: 1))
                        p.move(to: CGPoint(x: 6, y: 12))
                        p.addLine(to: CGPoint(x: 15, y: 5))
                        p.move(to: CGPoint(x: 9, y: 17))
                        p.addLine(to: CGPoint(x: 16, y: 16))
                    }
                    .stroke(style: .init(lineWidth: 2.7, lineCap: .round))
                    .frame(width: 18, height: 18)
                    .offset(x: 17, y: -6)
                    .accessibilityHidden(true)
                }
            Text("Eat It Up.")
                .font(.custom("IowanOldStyle-BlackItalic", size: 25))
            CaptureKeys(label: captureShortcutLabel())
                .padding(.top, 6)
            Text("Capture a selection, draft, or screenshot.")
                .font(.system(size: 12))
                .foregroundStyle(EatyInk.secondaryInk)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in max(length - 24, 192) }
    }

    private var emptyShelf: some View {
        VStack(spacing: 9) {
            EatyMark(note: 0, blink: 1)
                .rotationEffect(.degrees(8))
                .frame(width: 52, height: 52)
            Text("No tasks yet")
                .font(EatyInk.heading)
            Text("Add a task below or move a clip here.")
                .font(.system(size: 12))
                .foregroundStyle(EatyInk.secondaryInk)
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity)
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

// Honor explicit Markdown and preserve plain text without guessing its source or purpose.
private func queueTypography(_ text: String) -> AttributedString {
    var result = MarkdownHelper.attributedString(for: text)
    for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
        result[run.range].font = .system(size: 12.5, design: .monospaced)
    }
    return result
}

private struct QueueCardSurface: ViewModifier {
    let id: UUID

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, minHeight: 17, alignment: .topLeading)
            .padding(12)
            .cardBounds(id, for: RowAnchor.self)
            .contentShape(QueueLayout.rowShape)
    }
}

private struct NoteCardView: View {
    let note: StashNote
    let imageURL: URL?
    let isSelected: Bool
    let selectionNumber: Int?
    let isFocused: Bool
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
    @State private var isHovered = false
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
                }
                .buttonStyle(.plain)
                .accessibilityHint("Pastes and removes this card, or copies and keeps it if there is no input")
            }
        }
        .overlay(alignment: .topLeading) {
            Button {
                onSelect(NSApp.currentEvent?.modifierFlags ?? [])
            } label: {
                InkCheck(checked: isSelected || isCompleting, number: selectionNumber)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect card" : "Select card")
            .accessibilityValue(selectionNumber.map { "Copy position \($0)" } ?? "")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .padding(.leading, 9)
            .padding(.top, 8.5)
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
                .foregroundStyle(EatyInk.secondaryInk)
                .help("Preview (Space)")
                .accessibilityLabel("Preview card")
                .padding(.leading, 9)
                .padding(.top, 33)
                .opacity(isHovered || isFocused ? 1 : 0)
                .allowsHitTesting(isHovered || isFocused)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityAction(named: "Preview") { if !isEditing { onPreview() } }
    }

    private var cardContent: some View {
        HStack(alignment: .top, spacing: 10) {
            if isEditing {
                TextField("", text: $editDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, design: .rounded))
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
                        let text = Text(queueTypography(note.content))
                            .font(.system(size: 13.5, design: .rounded))
                            .monospacedDigit()
                            .lineSpacing(2.5)
                        text
                            .foregroundStyle(showsCompletedStyle ? EatyInk.ink.opacity(0.6) : EatyInk.ink)
                            .strikethrough(showsCompletedStyle, color: .secondary)
                            .lineLimit(isExpanded ? nil : 3)
                            .truncationMode(.tail)
                            .cardBounds(note.id, for: PreviewAnchor.self)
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
                            .frame(maxHeight: isExpanded ? 260 : 116)
                            .cardBounds(note.id, for: PreviewAnchor.self)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )
                            .opacity(showsCompletedStyle ? 0.55 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: imageURL == nil ? nil : 38, alignment: .leading)
            }
        }
        .padding(.leading, 27)
        .modifier(QueueCardSurface(id: note.id))
    }
}

private struct CardPreview: View {
    @Environment(\.colorScheme) private var scheme
    let note: StashNote
    let imageURL: URL?
    let order: [UUID]
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left").frame(width: 22, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close preview")
                Text("Preview").font(.custom("IowanOldStyle-Bold", size: 16))
                if order.count > 1, let index = order.firstIndex(of: note.id) {
                    Text("↑ ↓  \(index + 1)/\(order.count)")
                        .monospacedDigit()
                        .foregroundStyle(EatyInk.secondaryInk)
                        .accessibilityLabel("Card \(index + 1) of \(order.count), up and down to browse")
                }
                Spacer()
                Text("Space / Esc").foregroundStyle(EatyInk.secondaryInk)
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
                        Label("Screenshot unavailable", systemImage: "photo").foregroundStyle(EatyInk.secondaryInk)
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
            .id(note.id)
        }
        .background(EatyInk.page(scheme))
    }
}

private struct CompletionButton: View {
    let isDone: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            InkCheck(checked: isDone, isTask: true)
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
            CompletionButton(isDone: todo.isDone, action: onToggleDone)

            if isEditing {
                TextField("", text: $editDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, design: .rounded))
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
                Text(queueTypography(todo.title))
                    .font(.system(size: 13.5, design: .rounded))
                    .lineSpacing(2.5)
                    .foregroundStyle(todo.isDone ? EatyInk.ink.opacity(0.6) : EatyInk.ink)
                    .strikethrough(todo.isDone, color: .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        onStartEdit()
                    }
            }
        }
        .modifier(QueueCardSurface(id: todo.id))
        .contextMenu {
            Button("Move to Clips") { onMoveToStash() }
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
