import Foundation
import SQLite3

/// The database commits the current document and its per-item history together.
struct LocalChangeHistory {
    let url: URL

    struct Snapshot {
        let document: StashDocument
        let revision: Int64
        let encoded: String
    }

    private enum StorageError: LocalizedError {
        case database(String)
        case missingSnapshot
        case staleRevision

        var errorDescription: String? {
            switch self {
            case .database(let message): message
            case .missingSnapshot: "Local history has no current snapshot."
            case .staleRevision: "The local store changed in another instance."
            }
        }
    }

    private struct Change {
        let type: String
        let id: UUID
        let before: String?
        let after: String?
        let beforePosition: Int?
        let afterPosition: Int?
    }

    func loadOrImport(legacy: () throws -> StashDocument) throws -> Snapshot {
        try withDatabase(create: true) { db in
            try execute(db, "PRAGMA journal_mode = WAL")
            return try transaction(db) {
                try execute(db, """
                    CREATE TABLE IF NOT EXISTS current_state (
                        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                        revision INTEGER NOT NULL,
                        document_json TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS change_events (
                        id INTEGER PRIMARY KEY,
                        recorded_at TEXT NOT NULL,
                        action TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS item_changes (
                        event_id INTEGER NOT NULL REFERENCES change_events(id),
                        item_type TEXT NOT NULL,
                        item_id TEXT NOT NULL,
                        before_json TEXT,
                        after_json TEXT,
                        before_position INTEGER,
                        after_position INTEGER,
                        PRIMARY KEY (event_id, item_type, item_id)
                    );
                    CREATE INDEX IF NOT EXISTS item_history ON item_changes(item_id, event_id);
                    """)
                if let snapshot = try readSnapshot(db) { return snapshot }

                let document = try legacy()
                let changes = try changes(from: StashDocument(), to: document)
                let revision = changes.isEmpty ? 0 : try record(db, action: "Imported baseline", changes: changes)

                let encoded = try json(document)
                try statement(db, "INSERT INTO current_state VALUES (1, ?, ?)") { query in
                    sqlite3_bind_int64(query, 1, revision)
                    try bind(encoded, to: query, at: 2, db: db)
                    try finish(query, db: db)
                }
                return Snapshot(document: document, revision: revision, encoded: encoded)
            }
        }
    }

    func save(_ document: StashDocument, expecting snapshot: Snapshot, action: String) throws -> Snapshot {
        try withDatabase(create: false) { db in
            try transaction(db) {
                // Reuse the decoded document only if the database still contains
                // exactly the snapshot we loaded, including after a file replacement.
                try statement(db, "SELECT 1 FROM current_state WHERE singleton = 1 AND revision = ? AND document_json = ?") { query in
                    sqlite3_bind_int64(query, 1, snapshot.revision)
                    try bind(snapshot.encoded, to: query, at: 2, db: db)
                    switch sqlite3_step(query) {
                    case SQLITE_ROW: break
                    case SQLITE_DONE: throw StorageError.staleRevision
                    default: throw error(db)
                    }
                }
                let changes = try changes(from: snapshot.document, to: document)
                guard !changes.isEmpty else { return snapshot }
                let encoded = try json(document)

                let newRevision = try record(db, action: action, changes: changes)
                try statement(db, "UPDATE current_state SET revision = ?, document_json = ? WHERE singleton = 1") { query in
                    sqlite3_bind_int64(query, 1, newRevision)
                    try bind(encoded, to: query, at: 2, db: db)
                    try finish(query, db: db)
                }
                return Snapshot(document: document, revision: newRevision, encoded: encoded)
            }
        }
    }

    /// Read on demand. A move to Shelf or a merge is not a deletion.
    func recentlyRemoved(excluding currentIDs: Set<UUID>) throws -> [StashNote] {
        try withDatabase(create: false) { db in
            try statement(db, """
                SELECT c.item_id, c.before_json
                FROM item_changes c JOIN change_events e ON e.id = c.event_id
                WHERE c.item_type = 'stash' AND c.after_json IS NULL
                  AND NOT EXISTS (
                    SELECT 1 FROM item_changes newer WHERE newer.item_id = c.item_id
                      AND newer.item_type = 'stash' AND newer.event_id > c.event_id
                  )
                  AND (e.action IN ('Inserted', 'Deleted')
                    OR (e.action = 'Undo' AND (
                        SELECT event.action FROM item_changes prior
                        JOIN change_events event ON event.id = prior.event_id
                        WHERE prior.item_id = c.item_id AND prior.event_id < c.event_id
                          AND prior.item_type = 'stash' AND prior.before_json IS NULL
                        ORDER BY prior.event_id DESC LIMIT 1
                    ) = 'Card restored'))
                ORDER BY c.event_id DESC, c.before_position
                """) { query in
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                var notes: [StashNote] = []
                while notes.count < 20 {
                    switch sqlite3_step(query) {
                    case SQLITE_DONE: return notes
                    case SQLITE_ROW:
                        guard let id = UUID(uuidString: String(cString: sqlite3_column_text(query, 0))),
                              !currentIDs.contains(id),
                              let raw = sqlite3_column_text(query, 1) else { continue }
                        let data = Data(bytes: raw, count: Int(sqlite3_column_bytes(query, 1)))
                        notes.append(try decoder.decode(StashNote.self, from: data))
                    default: throw error(db)
                    }
                }
                return notes
            }
        }
    }

    private func readSnapshot(_ db: OpaquePointer) throws -> Snapshot? {
        try statement(db, "SELECT revision, document_json FROM current_state WHERE singleton = 1") { query in
            switch sqlite3_step(query) {
            case SQLITE_ROW:
                guard let raw = sqlite3_column_text(query, 1) else { throw StorageError.missingSnapshot }
                let bytes = Data(bytes: raw, count: Int(sqlite3_column_bytes(query, 1)))
                return Snapshot(document: try JSONDecoder().decode(StashDocument.self, from: bytes),
                                revision: sqlite3_column_int64(query, 0), encoded: String(decoding: bytes, as: UTF8.self))
            case SQLITE_DONE: return nil
            default: throw error(db)
            }
        }
    }

    private func record(_ db: OpaquePointer, action: String, changes: [Change]) throws -> Int64 {
        try statement(db, """
            INSERT INTO change_events (recorded_at, action)
            VALUES (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), ?)
            """) { query in
                try bind(action, to: query, at: 1, db: db)
                try finish(query, db: db)
            }
        let eventID = sqlite3_last_insert_rowid(db)
        try statement(db, "INSERT INTO item_changes VALUES (?, ?, ?, ?, ?, ?, ?)") { query in
            for change in changes {
                sqlite3_bind_int64(query, 1, eventID)
                try bind(change.type, to: query, at: 2, db: db)
                try bind(change.id.uuidString, to: query, at: 3, db: db)
                try bind(change.before, to: query, at: 4, db: db)
                try bind(change.after, to: query, at: 5, db: db)
                if let before = change.beforePosition { sqlite3_bind_int64(query, 6, Int64(before)) }
                if let after = change.afterPosition { sqlite3_bind_int64(query, 7, Int64(after)) }
                try finish(query, db: db)
                sqlite3_reset(query)
                sqlite3_clear_bindings(query)
            }
        }
        return eventID
    }

    private func changes(from before: StashDocument, to after: StashDocument) throws -> [Change] {
        try itemChanges(before.notes, after.notes, type: "stash")
            + itemChanges(before.todos, after.todos, type: "shelf")
    }

    private func itemChanges<Item: Identifiable & Encodable & Equatable>(
        _ before: [Item], _ after: [Item], type: String
    ) throws -> [Change] where Item.ID == UUID {
        let oldPositions = Dictionary(before.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newPositions = Dictionary(after.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reordered = before.map(\.id).filter { newPositions[$0] != nil }
            != after.map(\.id).filter { oldPositions[$0] != nil }
        let ids = before.map(\.id) + after.map(\.id).filter { oldPositions[$0] == nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try ids.compactMap { id in
            let oldIndex = oldPositions[id]
            let newIndex = newPositions[id]
            let old = oldIndex.map { before[$0] }
            let new = newIndex.map { after[$0] }
            guard old != new || (reordered && oldIndex != newIndex) else { return nil }
            return Change(type: type, id: id,
                          before: try old.map { String(decoding: try encoder.encode($0), as: UTF8.self) },
                          after: try new.map { String(decoding: try encoder.encode($0), as: UTF8.self) },
                          beforePosition: oldIndex, afterPosition: newIndex)
        }
    }

    private func json(_ document: StashDocument) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(document), as: UTF8.self)
    }

    private func withDatabase<T>(create: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        let code = sqlite3_open_v2(url.path, &db, flags, nil)
        defer { sqlite3_close(db) }
        guard code == SQLITE_OK, let db else { throw error(db) }
        sqlite3_busy_timeout(db, 1_000)
        try execute(db, "PRAGMA foreign_keys = ON")
        try execute(db, "PRAGMA synchronous = FULL")
        return try body(db)
    }

    private func transaction<T>(_ db: OpaquePointer, _ body: () throws -> T) throws -> T {
        try execute(db, "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute(db, "COMMIT")
            return result
        } catch {
            try? execute(db, "ROLLBACK")
            throw error
        }
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error(db) }
    }

    private func statement<T>(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw error(db) }
        return try body(query)
    }

    private func bind(_ text: String?, to query: OpaquePointer, at index: Int32, db: OpaquePointer) throws {
        let code: Int32
        if let text {
            code = sqlite3_bind_text(query, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        } else {
            code = sqlite3_bind_null(query, index)
        }
        guard code == SQLITE_OK else { throw error(db) }
    }

    private func finish(_ query: OpaquePointer, db: OpaquePointer) throws {
        guard sqlite3_step(query) == SQLITE_DONE else { throw error(db) }
    }

    private func error(_ db: OpaquePointer?) -> StorageError {
        .database(String(cString: sqlite3_errmsg(db)))
    }
}
