import Foundation
import GRDB
import MVFoundation
import Synchronization

/// settings.json、path-rules.json、profiles.json 与 state.sqlite 的真实设置存储。
public final class FileSettingsStore: SettingsStore {
    private struct State {
        var memories: [Location: BookMemory]
        var pending: [Location: BookMemory] = [:]
        var observers: [UUID: AsyncStream<SettingsChange>.Continuation] = [:]
        var errors: [String: String] = [:]
        /// 正在写入的全局变化来自 `rememberDisplayMode`；只在 settings.json 的串行队列上置位和取走。
        var remembersDisplayMode = false
        var timer: (any DispatchSourceTimer)?
    }

    private let settings: JSONDocumentStore<GlobalSettings>
    private let rules: JSONDocumentStore<[PathRule]>
    private let profileStore: JSONDocumentStore<[DisplayProfile]>
    private let database: DatabaseQueue
    private let state: Mutex<State>
    private let queue = DispatchQueue(label: "MacView.BookMemory")

    private static let settingsVersion = 1
    private static let pathRulesVersion = 1
    private static let profilesVersion = 1

    public static func validateDocument(_ item: String, data: Data) throws {
        switch item {
        case "settings.json":
            _ = try JSONDocumentStore<GlobalSettings>.decode(data, version: settingsVersion, valueDecoder: decodeGlobal)
        case "path-rules.json": try JSONDocumentStore<[PathRule]>.validate(data, version: pathRulesVersion)
        case "profiles.json": try JSONDocumentStore<[DisplayProfile]>.validate(data, version: profilesVersion)
        default: throw CocoaError(.fileReadUnknown)
        }
    }

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = try JSONDocumentStore(fileURL: directory.appending(path: "settings.json"), version: Self.settingsVersion,
                                         defaultValue: .default, valueDecoder: Self.decodeGlobal)
        rules = try JSONDocumentStore(fileURL: directory.appending(path: "path-rules.json"), version: Self.pathRulesVersion, defaultValue: [])
        profileStore = try JSONDocumentStore(fileURL: directory.appending(path: "profiles.json"), version: Self.profilesVersion, defaultValue: [])
        var configuration = Configuration()
        configuration.prepareDatabase { database in
            try Self.enableWriteAheadLogging(database)
            try database.execute(sql: "PRAGMA synchronous = FULL")
        }
        database = try DatabaseQueue(path: directory.appending(path: "state.sqlite").path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("book-memory-v1") { database in
            try database.create(table: "book_memory") { table in
                table.column("location", .text).primaryKey()
                table.column("memory", .blob).notNull()
            }
        }
        try migrator.migrate(database)
        let memories = try database.read { database in
            try Row.fetchAll(database, sql: "SELECT memory FROM book_memory").map { row in
                try JSONDecoder().decode(BookMemory.self, from: row["memory"] as Data)
            }
        }
        state = Mutex(State(memories: Dictionary(uniqueKeysWithValues: memories.map { ($0.book, $0) })))
        settings.observe { [weak self] change in self?.documentChanged(change, file: "settings.json", change: .global) }
        rules.observe { [weak self] change in self?.documentChanged(change, file: "path-rules.json", change: .pathRules) }
        profileStore.observe { [weak self] change in self?.documentChanged(change, file: "profiles.json", change: .profiles) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do { try self.writePending() }
            catch { self.reportMemoryError(error) }
        }
        state.withLock { $0.timer = timer }
        timer.resume()
    }

    deinit {
        let observers = state.withLock { current in
            current.timer?.cancel()
            return Array(current.observers.values)
        }
        for observer in observers { observer.finish() }
    }

    public func global() async -> GlobalSettings { settings.value() }

    public func updateGlobal(_ change: @Sendable (inout GlobalSettings) -> Void) async throws {
        try await settings.update(change)
    }

    public func rememberDisplayMode(_ mode: BookSettings) async throws {
        let current = settings.value().defaultBook
        guard current.applying(mode) != current else { return }
        do {
            try await settings.update { [self] global in
                global.defaultBook = global.defaultBook.applying(mode)
                state.withLock { $0.remembersDisplayMode = true }
            }
        } catch {
            state.withLock { $0.remembersDisplayMode = false }
            throw error
        }
    }

    public func pathRules() async -> [PathRule] { rules.value() }

    public func updatePathRules(_ change: @Sendable (inout [PathRule]) -> Void) async throws {
        try await rules.update(change)
    }

    public func profiles() async -> [DisplayProfile] { profileStore.value() }

    public func updateProfiles(_ change: @Sendable (inout [DisplayProfile]) -> Void) async throws {
        try await profileStore.update(change)
    }

    public func resolve(for book: Location) async -> ResolvedBookSettings {
        var resolved = settings.value().defaultBook
        for rule in PathRule.matching(rules.value(), for: book) { resolved = resolved.applying(rule.settings) }
        if let memory = state.withLock({ $0.memories[book] }) { resolved = resolved.applying(memory.settings) }
        return resolved
    }

    public func bookMemory(for book: Location) async -> BookMemory? { state.withLock { $0.memories[book] } }

    public func saveBookMemory(_ memory: BookMemory) async {
        state.withLock { current in
            current.memories[memory.book] = memory
            current.pending[memory.book] = memory
        }
    }

    /// 按位置前缀迁移书及所有记忆的上次页；目标已有记忆时保留目标。
    public func relocateBookMemory(from source: Location, to target: Location) async {
        guard source != target, !target.layers.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { continuation.resume() }
                do {
                    try writePending()
                    try state.withLock { current in
                        func rebase(_ location: Location) -> Location {
                            guard location.hasPrefix(source), let index = source.layers.indices.last else { return location }
                            var layers = target.layers
                            layers[layers.count - 1] += location.layers[index].dropFirst(source.layers[index].count)
                            layers += location.layers.dropFirst(index + 1)
                            return Location(root: target.root, layers: layers)
                        }
                        let original = current.memories
                        var updated = original.filter { !$0.key.hasPrefix(source) }
                        for (book, var memory) in updated {
                            memory.lastPage = memory.lastPage.map(rebase)
                            updated[book] = memory
                        }
                        for (book, var memory) in original where book.hasPrefix(source) {
                            memory.book = rebase(book)
                            memory.lastPage = memory.lastPage.map(rebase)
                            if updated[memory.book] == nil { updated[memory.book] = memory }
                        }
                        let removed = original.keys.filter { updated[$0] == nil }
                        let changed = updated.filter { original[$0.key] != $0.value }
                        guard !removed.isEmpty || !changed.isEmpty else { return }
                        let encoder = JSONEncoder()
                        try database.write { database in
                            for book in removed {
                                try database.execute(sql: "DELETE FROM book_memory WHERE location = ?", arguments: [try book.canonicalJSONKey()])
                            }
                            for (book, memory) in changed {
                                try database.execute(sql: "INSERT INTO book_memory (location, memory) VALUES (?, ?) ON CONFLICT(location) DO UPDATE SET memory = excluded.memory", arguments: [try book.canonicalJSONKey(), try encoder.encode(memory)])
                            }
                        }
                        current.memories = updated
                        for book in removed { current.pending[book] = nil }
                        for book in changed.keys { current.pending[book] = nil }
                    }
                } catch { reportMemoryError(error) }
            }
        }
    }

    /// 将合并的书记忆用单个事务写入；退出前调用，错误交给组合根。
    public func flush() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                do { try writePending(); continuation.resume() }
                catch { reportMemoryError(error); continuation.resume(throwing: error) }
            }
        }
    }

    public func changes() -> AsyncStream<SettingsChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: SettingsChange.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
        }
        state.withLock { current in
            current.observers[id] = continuation
            for (file, message) in current.errors { continuation.yield(.fileError(file: file, message: message)) }
        }
        return stream
    }

    private func documentChanged(_ document: DocumentChange, file: String, change: SettingsChange) {
        state.withLock { current in
            let event: SettingsChange
            switch document {
            case .reloaded: current.errors.removeValue(forKey: file); event = change
            case let .fileError(message): current.errors[file] = message; event = .fileError(file: file, message: message)
            }
            if event == .global, current.remembersDisplayMode {
                current.remembersDisplayMode = false
                for observer in current.observers.values { observer.yield(.displayModeRemembered) }
            }
            for observer in current.observers.values { observer.yield(event) }
        }
    }

    private func reportMemoryError(_ error: any Error) {
        documentChanged(.fileError(message: error.localizedDescription), file: "state.sqlite", change: .global)
    }

    private static func enableWriteAheadLogging(_ database: Database) throws {
        var deadline: ContinuousClock.Instant?
        while true {
            do {
                try database.execute(sql: "PRAGMA journal_mode = WAL")
                return
            } catch let error as DatabaseError {
                guard error.resultCode == .SQLITE_BUSY else { throw error }
                let now = ContinuousClock.now
                let retryDeadline = deadline ?? now + .seconds(5)
                deadline = retryDeadline
                guard now.duration(to: retryDeadline) >= .milliseconds(20) else { throw error }
                Thread.sleep(for: .milliseconds(20))
            }
        }
    }

    private func writePending() throws {
        let pending = state.withLock { current in
            let pending = current.pending
            current.pending.removeAll(keepingCapacity: true)
            return pending
        }
        guard !pending.isEmpty else { return }
        do {
            let encoder = JSONEncoder()
            let rows = try pending.map { book, memory in
                (try book.canonicalJSONKey(), try encoder.encode(memory))
            }
            try database.write { database in
                for (location, memory) in rows {
                    try database.execute(sql: "INSERT INTO book_memory (location, memory) VALUES (?, ?) "
                        + "ON CONFLICT(location) DO UPDATE SET memory = excluded.memory", arguments: [location, memory])
                }
            }
            _ = state.withLock { $0.errors.removeValue(forKey: "state.sqlite") }
        } catch {
            // 失败的批次留待显式 flush 或下一次定时写入；期间的新值优先。
            state.withLock { current in current.pending.merge(pending) { newer, _ in newer } }
            throw error
        }
    }

    private static func decodeGlobal(_ data: Data) throws -> (GlobalSettings, String?) {
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default))
        let object = try JSONSerialization.jsonObject(with: data)
        var missing: [String] = []
        let merged = filling(object, defaults: defaults, path: "", missing: &missing)
        let value = try JSONDecoder().decode(GlobalSettings.self, from: JSONSerialization.data(withJSONObject: merged, options: [.fragmentsAllowed]))
        return (value, missing.isEmpty ? nil : String(localized: "缺少全局字段，已补默认值：\(missing.sorted().joined(separator: ", "))", bundle: .main))
    }

    private static let optionalGlobalFields: Set<String> = [
        "fileOperations", "historyLimit", "appearance", "defaultBook.effects", "defaultBook.background",
    ]

    private static func filling(_ object: Any, defaults: Any, path: String, missing: inout [String]) -> Any {
        guard var object = object as? [String: Any], let defaults = defaults as? [String: Any] else { return object }
        for (key, value) in defaults {
            let field = path.isEmpty ? key : path + "." + key
            if let present = object[key] { object[key] = filling(present, defaults: value, path: field, missing: &missing) }
            else {
                object[key] = value
                if !optionalGlobalFields.contains(field), !field.hasPrefix("appearance.") { missing.append(field) }
            }
        }
        return object
    }
}

private extension Thread {
    static func sleep(for duration: Duration) {
        let components = duration.components
        sleep(forTimeInterval: TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000)
    }
}
