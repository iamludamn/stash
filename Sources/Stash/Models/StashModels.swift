import Foundation

enum PanelPage {
    case stash
    case shelf

    var title: String {
        switch self {
        case .stash: "Later"
        case .shelf: "Keep"
        }
    }

    var moveTitle: String { "Move to \(title)" }
    var other: PanelPage { self == .stash ? .shelf : .stash }
}

struct StashNote: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var content: String
    var imagePath: String?
    var videoURL: URL?
    var hasMedia: Bool { imagePath != nil || videoURL != nil }
    var availableVideo: URL? {
        guard let videoURL, videoURL.isFileURL, FileManager.default.isReadableFile(atPath: videoURL.path) else { return nil }
        return videoURL
    }
    var isDone: Bool
    var createdAt: Date
    var updatedAt: Date
    var sourceApp: String?

    init(
        id: UUID = UUID(),
        content: String,
        imagePath: String? = nil,
        videoURL: URL? = nil,
        isDone: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        sourceApp: String? = nil
    ) {
        self.id = id
        self.content = content
        self.imagePath = imagePath
        self.videoURL = videoURL
        self.isDone = isDone
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceApp = sourceApp
    }
}

struct StashTodo: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var title: String
    var isDone: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        isDone: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.isDone = isDone
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct StashDocument: Codable, Equatable {
    var notes: [StashNote]
    var todos: [StashTodo]

    init(notes: [StashNote] = [], todos: [StashTodo] = []) {
        self.notes = notes
        self.todos = todos
    }

    private struct LegacySection: Codable {
        var notes: [StashNote]
    }

    private enum CodingKeys: String, CodingKey {
        case notes
        case todos
        case sections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let flat = try container.decodeIfPresent([StashNote].self, forKey: .notes) {
            self.notes = flat
        } else if let legacy = try container.decodeIfPresent([LegacySection].self, forKey: .sections) {
            self.notes = legacy.flatMap(\.notes)
        } else {
            self.notes = []
        }
        self.todos = try container.decodeIfPresent([StashTodo].self, forKey: .todos) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(notes, forKey: .notes)
        if !todos.isEmpty {
            try container.encode(todos, forKey: .todos)
        }
    }
}

enum MarkdownHelper {
    static func attributedString(for text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: text, options: options) {
            return parsed
        }
        return AttributedString(text)
    }

    static func exportMarkdown(document: StashDocument) -> String {
        var blocks: [String] = []

        if !document.todos.isEmpty {
            var todoLines = ["## \(PanelPage.shelf.title)"]
            for todo in document.todos {
                let box = todo.isDone ? "[x]" : "[ ]"
                let flattened = todo.title.replacingOccurrences(of: "\n", with: "\n  ")
                todoLines.append("- \(box) \(flattened)")
            }
            blocks.append(todoLines.joined(separator: "\n"))
        }

        if !document.notes.isEmpty {
            var noteLines: [String] = document.todos.isEmpty ? [] : ["## \(PanelPage.stash.title)"]
            for note in document.notes {
                let box = note.isDone ? "[x]" : "[ ]"
                let flattened = note.content
                    .replacingOccurrences(of: "\n", with: "\n  ")
                if let img = note.imagePath {
                    if flattened.isEmpty {
                        noteLines.append("- \(box) ![screenshot](shots/\(img))")
                    } else {
                        noteLines.append("- \(box) \(flattened)\n  ![screenshot](shots/\(img))")
                    }
                } else if let video = note.videoURL {
                    let prefix = flattened.isEmpty ? "" : flattened + "\n  "
                    noteLines.append("- \(box) \(prefix)[Recording](<\(video.absoluteString)>)")
                } else {
                    noteLines.append("- \(box) \(flattened)")
                }
            }
            blocks.append(noteLines.joined(separator: "\n"))
        }

        return blocks.joined(separator: "\n\n")
    }
}
