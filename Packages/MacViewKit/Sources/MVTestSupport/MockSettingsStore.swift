import Foundation
import MVFoundation
import MVSettings
import Synchronization

/// 内存中的设置。分层解析与真实实现的规则相同：全局 ⊕ 匹配的路径规则（越具体越靠后）⊕ 书记忆。
public final class MockSettingsStore: SettingsStore {
    private struct State {
        var global: GlobalSettings
        var rules: [PathRule]
        var profiles: [DisplayProfile]
        var memories: [Location: BookMemory]
        var observers: [UUID: AsyncStream<SettingsChange>.Continuation] = [:]

        func notify(_ change: SettingsChange) {
            observers.values.forEach { $0.yield(change) }
        }
    }

    private let state: Mutex<State>

    public init(global: GlobalSettings = .default, pathRules: [PathRule] = [], profiles: [DisplayProfile] = [], memories: [BookMemory] = []) {
        state = Mutex(State(global: global, rules: pathRules, profiles: profiles, memories: Dictionary(memories.map { ($0.book, $0) }) { _, last in last }))
    }

    public func resolve(for book: Location) async -> ResolvedBookSettings {
        state.withLock { current in
            let rules = current.rules.enumerated()
                .filter { book.hasPrefix($0.element.prefix) }
                .sorted { (Self.depth(of: $0.element.prefix), $0.offset) < (Self.depth(of: $1.element.prefix), $1.offset) }
            var settings = current.global.defaultBook
            for rule in rules {
                settings = settings.applying(rule.element.settings)
            }
            if let memory = current.memories[book] {
                settings = settings.applying(memory.settings)
            }
            return settings
        }
    }

    public func bookMemory(for book: Location) async -> BookMemory? {
        state.withLock { $0.memories[book] }
    }

    public func saveBookMemory(_ memory: BookMemory) async {
        state.withLock { $0.memories[memory.book] = memory }
    }

    public func relocateBookMemory(from source: Location, to target: Location) async {
        guard source != target, !target.layers.isEmpty else { return }
        state.withLock { current in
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
            current.memories = updated
        }
    }

    public func global() async -> GlobalSettings {
        state.withLock { $0.global }
    }

    public func updateGlobal(_ change: @Sendable (inout GlobalSettings) -> Void) async throws {
        state.withLock { current in
            change(&current.global)
            current.notify(.global)
        }
    }

    public func rememberDisplayMode(_ mode: BookSettings) async throws {
        state.withLock { current in
            let next = current.global.defaultBook.applying(mode)
            guard next != current.global.defaultBook else { return }
            current.global.defaultBook = next
            current.notify(.displayModeRemembered)
            current.notify(.global)
        }
    }

    public func pathRules() async -> [PathRule] {
        state.withLock { $0.rules }
    }

    public func updatePathRules(_ change: @Sendable (inout [PathRule]) -> Void) async throws {
        state.withLock { current in
            change(&current.rules)
            current.notify(.pathRules)
        }
    }

    public func profiles() async -> [DisplayProfile] {
        state.withLock { $0.profiles }
    }

    public func updateProfiles(_ change: @Sendable (inout [DisplayProfile]) -> Void) async throws {
        state.withLock { current in
            change(&current.profiles)
            current.notify(.profiles)
        }
    }

    public func changes() -> AsyncStream<SettingsChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: SettingsChange.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
        }
        state.withLock { $0.observers[id] = continuation }
        return stream
    }

    /// 规则前缀的组件数，越大越具体。
    private static func depth(of location: Location) -> Int {
        location.layers.reduce(0) { $0 + $1.count }
    }
}
