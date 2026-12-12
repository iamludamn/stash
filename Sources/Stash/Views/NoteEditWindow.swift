import SwiftUI

struct PopoutNoteEditorView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var draft: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(
        initialText: String,
        onSave: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: initialText)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $draft)
                .font(.system(size: 13.5, design: .rounded))
                .scrollContentBackground(.hidden)
                .padding(14)

            Divider()

            HStack {
                Text("Markdown supported")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    onSave(draft)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .tint(EatyInk.ink)
        .background(EatyInk.page(scheme))
    }
}
