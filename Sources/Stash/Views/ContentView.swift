import AppKit
import AVKit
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
    let hotkeys: GlobalHotkeyManager
    var onRequestTypingFocus: () -> Void
    var onRequestPanelFocus: () -> Void
    var onInsertNote: (UUID) -> Void
    var onReviewRecording: (StashNote) -> Void
    var onReturn: () -> Void
    var onExecuteActionItem: (String) -> Void
    var borderStyle: PanelBorder.Style = .ink

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pageIndicator
    @State private var fadingNotes: Set<UUID> = []
    @State private var isComposerFocused: Bool = false
    @State private var composerHeight: CGFloat = 20
    @State private var isTodoComposerFocused: Bool = false
    @State private var todoComposerHeight: CGFloat = 20

    private func isCompleting(_ note: StashNote) -> Bool {
        note.isDone && store.completingNotes[note.id] == note.updatedAt
    }

    private var displayedNotes: [StashNote] {
        if store.showCompleted { return store.document.notes }
        let completing = store.completingNotes
        return store.document.notes.filter { !$0.isDone || completing[$0.id] == $0.updatedAt }
    }

    var body: some View {
        let panelShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let inlinePreview = store.preview?.image == nil ? store.preview?.note : nil
        let previewAnimation: Animation? = reduceMotion || inlinePreview == nil ? nil : .easeOut(duration: 0.14)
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
            .blur(radius: inlinePreview == nil || reduceMotion ? 0 : 4)
            .animation(previewAnimation, value: inlinePreview != nil)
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
                    if let note = inlinePreview {
                        CardPreview(note: note, previewKey: hotkeys.shortcutLabel(for: .preview), order: store.orderedVisibleNoteIDs, onClose: store.closePreview)
                            .clipShape(panelShape)
                            .transition(.preview(from: bounds[note.id].map { proxy[$0] }, in: proxy.size, reduced: reduceMotion))
                    }
                }
                .animation(previewAnimation, value: inlinePreview != nil)
            }
            .allowsHitTesting(inlinePreview != nil)
        }
        .overlay {
            if inlinePreview != nil, store.statusBanner != nil {
                VStack {
                    Spacer()
                    statusMessage.background(EatyInk.paper(colorScheme), in: Capsule())
                        .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
            }
            if store.isShowingShortcutHints && !store.isActionPaletteOpen
                && store.editingNoteID == nil && store.editingTodoID == nil {
                ZStack {
                    Color.black.opacity(0.10)
                    ShortcutHints(store: store, hotkeys: hotkeys, inComposer: store.panelPage == .stash ? isComposerFocused : isTodoComposerFocused)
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
        .modifier(PanelBorder(shape: panelShape, style: borderStyle))
        .tint(EatyInk.ink)
    }

    // MARK: - Panel pages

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
        let notes = displayedNotes
        let previewKey = hotkeys.shortcutLabel(for: .preview)
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                QueueScrollView(focus: store.editingNoteID ?? store.keyboardFocusedNoteID) {
                    // Measure mixed image/text rows before scrolling to the new card.
                    // Lazy height estimates can oscillate as the composer shrinks.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(notes) { note in
                            let completion = isCompleting(note)
                            let isFading = completion && (reduceMotion || fadingNotes.contains(note.id))
                            CompletingRowLayout(progress: isFading && !reduceMotion ? 1 : 0) {
                                NoteCardView(
                                    note: note,
                                    imageURL: note.imagePath.map { store.shotsDirectory.appendingPathComponent($0) },
                                    previewKey: previewKey,
                                    isSelected: store.selectedNoteIDs.contains(note.id),
                                    selectionNumber: numbers[note.id],
                                    isExpanded: store.expandedNoteIDs.contains(note.id),
                                    isEditing: store.editingNoteID == note.id,
                                    isCompleting: completion,
                                    editDraft: $store.inlineEditDraft,
                                    onSelect: { flags in
                                        onRequestPanelFocus()
                                        store.selectNote(note.id, additive: true, range: flags.contains(.shift))
                                    },
                                    onInsert: { onInsertNote(note.id) },
                                    onPlay: { onReviewRecording(note) },
                                    onCopyImage: { store.copyImage(for: note) },
                                    onCommitEdit: { store.commitInlineEdit() },
                                    onCancelEdit: { store.cancelInlineEdit() }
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
                        if notes.isEmpty {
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
            } else if store.keyboardFocusedNoteID != nil, store.editingNoteID == nil {
                cardActions
            }
            composerCard(
                page: .stash,
                text: $store.composerText,
                isFocused: $isComposerFocused,
                height: $composerHeight,
                placeholder: store.composerImage == nil ? "Add a note or paste an image" : "Add a caption",
                attachment: store.composerImage?.preview,
                undoManager: store.composerUndoManager,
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
                                    editDraft: $store.inlineEditDraft,
                                    onToggleDone: {
                                        store.toggleTodoDone(todo.id)
                                        onRequestPanelFocus()
                                    },
                                    onStartEdit: {
                                        guard !store.isEditing else { return }
                                        store.isPageHeaderFocused = false
                                        store.keyboardFocusedTodoID = todo.id
                                        store.beginInlineEdit()
                                    },
                                    onCommitEdit: { store.commitInlineEdit() },
                                    onCancelEdit: { store.cancelInlineEdit() },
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
                page: .shelf,
                text: $store.todoComposerText,
                isFocused: $isTodoComposerFocused,
                height: $todoComposerHeight,
                placeholder: "Add something to keep",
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
            .accessibilityLabel("Eaty, open \(PanelPage.stash.title)")
            .help("Open \(PanelPage.stash.title) · Right-click for Settings")
            .contextMenu {
                Button("Settings…") { onExecuteActionItem("panel.settings") }
            }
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

    private func pageTab(_ page: PanelPage) -> some View {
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
        .help("\(page.title) (\(hotkeys.shortcutLabel(for: page.openAction)))")
    }

    private var cardActions: some View {
        let count = store.selectedNoteIDs.count
        let separateSelection = store.hasExtendedSelection
        let target = store.returnTarget
        let numbered = if case .numbered = target { true } else { false }
        let quantity: String
        let subject: String
        if numbered {
            quantity = " \(count) numbered"
            subject = "\(count) cards as a numbered list"
        } else if count == 1 && separateSelection {
            quantity = " checked"
            subject = "the checked card"
        } else {
            quantity = separateSelection ? " 1" : ""
            subject = "the focused card"
        }
        let detail = store.pasteTargetName.map { "Paste \(subject) to \($0) and remove confirmed cards from \(PanelPage.stash.title)" }
            ?? "Copy \(subject) and keep in \(PanelPage.stash.title)"

        return HStack(spacing: 12) {
            Button(action: onReturn) {
                if target == nil {
                    Text("Select cards")
                } else if let target = store.pasteTargetName {
                    ViewThatFits(in: .horizontal) {
                        Text("↩  Paste\(quantity) to \(target)").fixedSize()
                        Text("↩  Paste\(quantity)")
                    }
                } else {
                    Text("↩  Copy\(quantity)")
                }
            }
            .disabled(target == nil)
            .accessibilityLabel(target == nil ? "Select cards to paste" : detail)
            .help(target == nil ? "Select cards to paste" : detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if separateSelection {
                Button("⌘C  Copy \(count)") { store.copyNotes(asList: false) }
                    .fixedSize()
                    .help("Copy the selected cards")
            }
            Button(hotkeys.shortcutLabel(for: .actions)) {
                onRequestPanelFocus()
                store.toggleActionPalette()
            }
            .fixedSize()
            .accessibilityLabel("Actions")
            .help("Actions (\(hotkeys.shortcutLabel(for: .actions)))")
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

    // MARK: - Action palette

    private var actionPaletteOverlay: some View {
        let items = store.currentActionPaletteItems(targetAppName: store.pasteTargetName)
        let removed = store.removedNotes
        let activeIdx = min(max(store.actionPaletteIndex, 0), max(items.count - 1, 0))

        return ZStack(alignment: .bottomTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.12)) {
                        store.cancelActionPalette()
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
                                        if let removed, let path = removed[index].imagePath {
                                            let url = store.shotsDirectory.appendingPathComponent(path)
                                            CardThumbnail(url: url, maxHeight: 22, maxWidth: 24)
                                                .id(url).frame(width: 24, height: 22)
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
                                        if let shortcut = item.shortcut(using: hotkeys) {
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
        page: PanelPage,
        text: Binding<String>,
        isFocused: Binding<Bool>,
        height: Binding<CGFloat>,
        placeholder: String,
        attachment: NSImage? = nil,
        undoManager: UndoManager? = nil,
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

            if let attachment {
                Button {
                    store.removeComposerImage()
                } label: {
                    Image(nsImage: attachment)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 54, height: 42)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove attached image")
                .help("Remove attached image")
            }

            ComposerTextView(
                text: text,
                isFocused: isFocused,
                contentHeight: height,
                placeholder: placeholder,
                focusTrigger: focusTrigger,
                canTakeFocus: { [store] in
                    store.panelPage == page && !store.hasAnyKeyboardFocus && !store.isEditing
                        && !store.isActionPaletteOpen && store.previewNoteID == nil
                },
                draftUndoManager: undoManager,
                hasAttachment: attachment != nil,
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
            CaptureKeys(label: hotkeys.shortcutLabel(for: .smartCapture))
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
            Text("Nothing saved yet")
                .font(EatyInk.heading)
            Text("Write below or move text from \(PanelPage.stash.title).")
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
@MainActor private final class FormattedCard {
    static let cache: NSCache<NSString, FormattedCard> = {
        let cache = NSCache<NSString, FormattedCard>()
        cache.countLimit = 512
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

@MainActor func queueTypography(_ text: String) -> AttributedString {
    let key = text as NSString
    if let cached = FormattedCard.cache.object(forKey: key) { return cached.value }
    var result = MarkdownHelper.attributedString(for: text)
    for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
        result[run.range].font = .system(size: 12.5, design: .monospaced)
    }
    FormattedCard.cache.setObject(FormattedCard(result), forKey: key, cost: text.utf8.count + result.runs.count * 128)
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
    let previewKey: String
    let isSelected: Bool
    let selectionNumber: Int?
    let isExpanded: Bool
    let isEditing: Bool
    let isCompleting: Bool
    @Binding var editDraft: String
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onInsert: () -> Void
    let onPlay: () -> Void
    let onCopyImage: () -> Void
    let onCommitEdit: () -> Void
    let onCancelEdit: () -> Void

    @FocusState private var inlineFocused: Bool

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
                .contextMenu {
                    if imageURL != nil { Button("Copy Image", action: onCopyImage) }
                }
                .accessibilityHint("Pastes and removes this card, or copies and keeps it if there is no input. Hold \(previewKey) to preview.")
            }
        }
        .overlay(alignment: .trailing) {
            if note.videoURL != nil && !isEditing {
                Button(action: onPlay) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 23))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
                .help("Play & Edit Prompt")
                .accessibilityLabel("Play & Edit Prompt")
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
                        Text(queueTypography(note.content))
                            .font(.system(size: 13.5, design: .rounded))
                            .monospacedDigit()
                            .lineSpacing(2.5)
                            .foregroundStyle(showsCompletedStyle ? EatyInk.ink.opacity(0.6) : EatyInk.ink)
                            .strikethrough(showsCompletedStyle, color: .secondary)
                            .lineLimit(isExpanded ? nil : 3)
                            .truncationMode(.tail)
                            .cardBounds(note.id, for: PreviewAnchor.self)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let video = note.videoURL {
                        Label(video.lastPathComponent, systemImage: "film")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(EatyInk.secondaryInk)
                    }

                    if let imageURL {
                        CardThumbnail(url: imageURL, maxHeight: isExpanded ? 260 : 116, maxWidth: 560)
                            .id(imageURL)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )
                            .opacity(showsCompletedStyle ? 0.55 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 27)
        .padding(.trailing, note.videoURL != nil && !isEditing ? 34 : 0)
        .modifier(QueueCardSurface(id: note.id))
    }
}

private struct RecordingPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = AVPlayer(url: url)
        view.player?.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct CardPreview: View {
    @Environment(\.colorScheme) private var scheme
    let note: StashNote
    let previewKey: String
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
                Text("Release \(previewKey)").foregroundStyle(EatyInk.secondaryInk)
            }
            .font(.system(size: 12))
            .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let url = note.availableVideo {
                        RecordingPreview(url: url)
                            .aspectRatio(16 / 9, contentMode: .fit)
                    } else if note.videoURL != nil {
                        Label("Recording unavailable", systemImage: "film").foregroundStyle(EatyInk.secondaryInk)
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
            Button(PanelPage.stash.moveTitle) { onMoveToStash() }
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
