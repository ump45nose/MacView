import Darwin
import Foundation
import MVFoundation
import SQLite3
import Synchronization
import Testing
@testable import MVSettings

@Test func documentDefaultsWriteOnlyOnUpdateAndKeepEnvelope() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "layout.json")
    let document = try JSONDocumentStore(fileURL: file, version: 3, defaultValue: ["width": 100])
    #expect(document.value() == ["width": 100])
    #expect(!FileManager.default.fileExists(atPath: file.path))
    let events = ChangeRecorder(document.changes())
    defer { events.cancel() }
    try await document.update { $0["width"] = 240 }
    try await settingsWait { events.values.contains(.reloaded) }
    let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(envelope["version"] as? Int == 3)
    #expect(envelope["value"] as? [String: Int] == ["width": 240])
    #expect(try JSONDocumentStore(fileURL: file, version: 3, defaultValue: [String: Int]()).value() == document.value())
}

@Test func directoryAndFileMonitoringSurviveAtomicReplacementAndInPlaceWrites() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "layout.json")
    let document = try JSONDocumentStore(fileURL: file, version: 1, defaultValue: 0)
    let events = ChangeRecorder(document.changes())
    defer { events.cancel() }
    for value in 1...3 {
        let before = events.values.count
        try writeSettingsDocument(value, to: file)
        try await settingsWait(timeout: .seconds(1)) {
            document.value() == value && events.values.count > before
        }
    }
    let before = events.values.count
    try Data(#"{"version":1,"value":4}"#.utf8).write(to: file)
    try await settingsWait(timeout: .seconds(1)) { document.value() == 4 && events.values.count > before }
    try FileManager.default.removeItem(at: file)
    try await settingsWait { document.value() == 0 }
    try writeSettingsDocument(5, to: file)
    try await settingsWait { document.value() == 5 }
}

@Test func rememberingDisplayModeMergesDefaultsAndMarksTheChange() async throws {
    let directory = try SettingsDirectory()
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    // 与现值相同不写文件，也不发通知。
    try await store.rememberDisplayMode(BookSettings(browseMode: .paged, pageMode: .single))
    #expect(!FileManager.default.fileExists(atPath: directory.url.appending(path: "settings.json").path))
    try await store.rememberDisplayMode(BookSettings(browseMode: .waterfall, pageMode: .double))
    try await store.updateGlobal { $0.defaultBook.scaleMode = .fitWidth }
    try await settingsWait { events.values.count >= 3 }
    #expect(events.values == [.displayModeRemembered, .global, .global])
    let defaults = await store.global().defaultBook
    #expect(defaults.browseMode == .waterfall && defaults.pageMode == .double && defaults.scaleMode == .fitWidth)
    #expect(try await FileSettingsStore(directory: directory.url).global().defaultBook == defaults)
}

@Test func malformedAndFutureDocumentsKeepTheLastGoodValue() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "layout.json")
    try writeSettingsDocument(10, to: file)
    let document = try JSONDocumentStore(fileURL: file, version: 1, defaultValue: 0)
    let events = ChangeRecorder(document.changes())
    defer { events.cancel() }
    try Data("{\n  \"version\":1,\n  \"value\": ]\n}".utf8).write(to: file, options: .atomic)
    try await settingsWait { events.values.contains { if case .fileError = $0 { true } else { false } } }
    #expect(document.value() == 10)
    let error = try #require(events.values.compactMap { event -> String? in
        if case let .fileError(message) = event { return message }; return nil
    }.last)
    #expect(error.contains("行") && error.contains("列"))
    try writeSettingsDocument(20, to: file, version: 2)
    try await settingsWait { events.values.contains { if case let .fileError(message) = $0 { message.contains("版本 2") } else { false } } }
    #expect(document.value() == 10)
    let count = events.values.count
    try writeSettingsDocument("wrong type", to: file)
    try await settingsWait { events.values.count > count }
    #expect(document.value() == 10)
    try writeSettingsDocument(30, to: file)
    try await settingsWait { document.value() == 30 }
}

@Test func startupErrorsAreDeliveredToLateSubscribers() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "layout.json")
    try writeSettingsDocument(20, to: file, version: 2)
    let document = try JSONDocumentStore(fileURL: file, version: 1, defaultValue: 7)
    #expect(document.value() == 7)
    var iterator = document.changes().makeAsyncIterator()
    let first = await iterator.next()
    #expect(first.map { if case let .fileError(message) = $0 { message.contains("行") && message.contains("列") } else { false } } == true)
    try Data("{ invalid".utf8).write(to: directory.url.appending(path: "settings.json"))
    let store = try FileSettingsStore(directory: directory.url)
    #expect(await store.global() == .default)
    var settingsIterator = store.changes().makeAsyncIterator()
    #expect(await settingsIterator.next().map { if case let .fileError(file, _) = $0 { file == "settings.json" } else { false } } == true)
}

@Test func missingGlobalFieldsAreFilledAndReportedWithoutRewritingTheFile() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    let data = Data(#"{"version":1,"value":{"defaultBook":{"sort":{"key":"size"}},"cache":{"rawBytes":123},"maxDecodeLongSide":4096}}"#.utf8)
    try data.write(to: file)
    let store = try FileSettingsStore(directory: directory.url)
    var expected = GlobalSettings.default
    expected.defaultBook.sort.key = .size
    expected.cache.rawBytes = 123
    expected.maxDecodeLongSide = 4096
    #expect(await store.global() == expected)
    var iterator = store.changes().makeAsyncIterator()
    let event = await iterator.next()
    #expect(event.map { if case let .fileError(file, message) = $0 {
        file == "settings.json" && message.contains("defaultBook.sort.ascending") && message.contains("prefetch")
            && message.contains("cache.thumbnailMemoryBytes") && message.contains("cache.preloadBytes")
    } else { false } } == true)
    #expect(try Data(contentsOf: file) == data)
}

@Test(arguments: [0, -1])
func nonPositiveCacheBudgetsAreConfigurationErrors(_ budget: Int) async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var settings = GlobalSettings.default
    settings.cache.thumbnailMemoryBytes = Int64(budget)
    try writeSettingsDocument(settings, to: file)
    let store = try FileSettingsStore(directory: directory.url)
    // 整份文件不采用，保留默认值；错误按文件报告，定位到出错的字段。
    #expect(await store.global() == .default)
    var iterator = store.changes().makeAsyncIterator()
    let message = await iterator.next().flatMap { if case let .fileError(file, message) = $0, file == "settings.json" { message } else { nil } }
    let line = try #require(String(decoding: Data(contentsOf: file), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        .firstIndex { $0.contains("thumbnailMemoryBytes") }) + 1
    #expect(message?.hasPrefix("第 \(line) 行") == true)
    #expect(message?.hasSuffix("thumbnailMemoryBytes 必须大于 0，现在是 \(budget)") == true)
    // 英文由 App 的 String Catalog 提供：按同一个键和参数格式化。
    let catalog = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../App/Resources/Localizable.xcstrings")
    let strings = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])["strings"] as? [String: Any]
    let english = try #require(((strings?["%@ 必须大于 0，现在是 %lld"] as? [String: Any])?["localizations"] as? [String: Any])
        .flatMap { ($0["en"] as? [String: Any])?["stringUnit"] as? [String: Any] }?["value"] as? String)
    #expect(String(format: english, "thumbnailMemoryBytes", Int64(budget)) == "thumbnailMemoryBytes must be greater than 0, got \(budget)")
}

@Test func globalRulesAndMemoryMergeByFieldAcrossArchiveLayers() async throws {
    let directory = try SettingsDirectory()
    let root = Location.Root.network(scheme: "smb", host: "nas", share: "Picture")
    let outer = Location(root: root, layers: [["Comics"]])
    let inner = outer.appending("Author")
    let book = inner.appending("collection.zip").appendingLayer(["volume", "book.zip"]).appendingLayer(["book"])
    var global = GlobalSettings.default
    global.defaultBook.browseMode = .waterfall
    global.defaultBook.allowUpscale = true
    try writeSettingsDocument(global, to: directory.url.appending(path: "settings.json"))
    // 故意把具体规则排在前面，确认匹配后按前缀深度应用。
    let rules = [
        PathRule(name: "作者", prefix: inner, settings: BookSettings(direction: .leftToRight, scaleMode: .fitWidth)),
        PathRule(name: "漫画", prefix: outer, settings: BookSettings(pageMode: .double, direction: .rightToLeft)),
        PathRule(name: "包内", prefix: inner.appending("collection.zip").appendingLayer(["volume"]), settings: BookSettings(sharpen: 0.25)),
    ]
    try writeSettingsDocument(rules, to: directory.url.appending(path: "path-rules.json"))
    let store = try FileSettingsStore(directory: directory.url)
    await store.saveBookMemory(BookMemory(book: book, settings: BookSettings(firstPageSingle: false, sort: SortSpec(key: .modified))))
    let resolved = await store.resolve(for: book)
    #expect(resolved.browseMode == .waterfall)
    #expect(resolved.allowUpscale)
    #expect(resolved.pageMode == .double)
    #expect(resolved.direction == .leftToRight)
    #expect(resolved.scaleMode == .fitWidth)
    #expect(resolved.sharpen == 0.25)
    #expect(!resolved.firstPageSingle)
    #expect(resolved.sort.key == .modified)
    #expect(await store.resolve(for: Location(root: .local, layers: book.layers)) == global.defaultBook)
    #expect(await store.resolve(for: Location(root: root, layers: [["ComicsOther", "a.zip"]])) == global.defaultBook)
    try await store.flush()
}

@Test func externalSettingsAndRulesEmitTheirOwnChangesWithinOneSecond() async throws {
    let directory = try SettingsDirectory()
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    var global = GlobalSettings.default
    global.maxDecodeLongSide = 2048
    try writeSettingsDocument(global, to: directory.url.appending(path: "settings.json"))
    try await settingsWait(timeout: .seconds(1)) { events.values.contains(.global) }
    #expect(await store.global().maxDecodeLongSide == 2048)
    let book = Location(root: .local, layers: [["comics", "a.zip"]])
    try writeSettingsDocument([PathRule(name: "目录", prefix: book.parent!, settings: BookSettings(pageMode: .double))],
                              to: directory.url.appending(path: "path-rules.json"))
    try await settingsWait(timeout: .seconds(1)) { events.values.contains(.pathRules) }
    #expect(await store.resolve(for: book).pageMode == .double)
    try await store.updateGlobal { $0.maxDecodeLongSide = 1024 }
    #expect(await (try FileSettingsStore(directory: directory.url)).global().maxDecodeLongSide == 1024)
}

@Test func updatePathRulesIsVisibleToResolveAndEmitsPathRules() async throws {
    let directory = try SettingsDirectory()
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    let book = Location(root: .local, layers: [["comics", "a.zip"]])
    let rule = PathRule(name: "目录", prefix: book.parent!, settings: BookSettings(pageMode: .double))
    try await store.updatePathRules { $0.append(rule) }
    #expect(await store.resolve(for: book).pageMode == .double)
    #expect(await store.pathRules() == [rule])
    let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: directory.url.appending(path: "path-rules.json"))) as? [String: Any])
    #expect(envelope["version"] as? Int == 1)
    try await settingsWait { events.values.contains(.pathRules) }
    #expect(await (try FileSettingsStore(directory: directory.url)).resolve(for: book).pageMode == .double)
}

@Test func aThousandBookMemoriesCoalesceFlushAndSurviveReopening() async throws {
    let directory = try SettingsDirectory()
    let memories = (0..<1000).map { index in
        let book = Location(root: .local, layers: [["books", "\(index).zip"], ["nested"]])
        return BookMemory(book: book, settings: BookSettings(pageMode: index.isMultiple(of: 2) ? .single : .double),
                          lastPage: book.appending("\(index).jpg"), lastPageIndex: index,
                          openedAt: Date(timeIntervalSince1970: Double(index)))
    }
    do {
        let store = try FileSettingsStore(directory: directory.url)
        for memory in memories {
            var stale = memory
            stale.lastPageIndex = -1
            await store.saveBookMemory(stale)
            await store.saveBookMemory(memory)
        }
        for memory in memories { #expect(await store.bookMemory(for: memory.book) == memory) }
        try await store.flush()
        try await store.flush()
    }
    let reopened = try FileSettingsStore(directory: directory.url)
    for memory in memories { #expect(await reopened.bookMemory(for: memory.book) == memory) }
}

@Test func periodicMemoryWritesPersistWithoutExplicitFlush() async throws {
    let directory = try SettingsDirectory()
    let store = try FileSettingsStore(directory: directory.url)
    let book = Location(root: .local, layers: [["book"]])
    let memory = BookMemory(book: book, lastPageIndex: 9)
    await store.saveBookMemory(memory)
    try await settingsWait(timeout: .seconds(2)) {
        let reopened = try FileSettingsStore(directory: directory.url)
        return await reopened.bookMemory(for: book) == memory
    }
}

@Test func stateDatabaseOpenSucceedsAfterWriteLockReleased() async throws {
    let directory = try SettingsDirectory()
    let path = directory.url.appending(path: "state.sqlite").path
    var connection: OpaquePointer?
    #expect(sqlite3_open(path, &connection) == SQLITE_OK)
    let sqlite = try #require(connection)
    defer {
        if connection != nil { sqlite3_close(sqlite) }
    }
    #expect(sqlite3_exec(sqlite, "PRAGMA journal_mode = DELETE", nil, nil, nil) == SQLITE_OK)
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(sqlite, "PRAGMA journal_mode", -1, &statement, nil) == SQLITE_OK)
    let modeStatement = try #require(statement)
    #expect(sqlite3_step(modeStatement) == SQLITE_ROW)
    let mode = sqlite3_column_text(modeStatement, 0).map { String(cString: $0) }
    #expect(mode?.lowercased() != "wal")
    #expect(sqlite3_finalize(modeStatement) == SQLITE_OK)
    #expect(sqlite3_exec(sqlite, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

    let result = Mutex<(done: Bool, error: String?)>((false, nil))
    DispatchQueue.global().async {
        do {
            _ = try FileSettingsStore(directory: directory.url)
            result.withLock { $0 = (true, nil) }
        } catch {
            result.withLock { $0 = (true, String(describing: error)) }
        }
    }
    try await Task.sleep(for: .milliseconds(200))
    #expect(!result.withLock { $0.done })
    // 打开方读取时持有共享锁，COMMIT 要等它释放。
    #expect(sqlite3_busy_timeout(sqlite, 2_000) == SQLITE_OK)
    #expect(sqlite3_exec(sqlite, "COMMIT", nil, nil, nil) == SQLITE_OK)
    #expect(sqlite3_close(sqlite) == SQLITE_OK)
    connection = nil

    try await settingsWait(timeout: .seconds(2)) { result.withLock { $0.done } }
    #expect(result.withLock { $0.error } == nil)
}

@Test func concurrentOpenAndClosePreservesBookMemory() async throws {
    let directory = try SettingsDirectory()
    let book = Location(root: .local, layers: [["books", "concurrent.zip"]])
    let memory = BookMemory(book: book, settings: BookSettings(pageMode: .double),
                            lastPage: book.appending("42.jpg"), lastPageIndex: 42,
                            openedAt: Date(timeIntervalSince1970: 42))
    do {
        let store = try FileSettingsStore(directory: directory.url)
        await store.saveBookMemory(memory)
        try await store.flush()
    }

    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<50 {
            group.addTask {
                let store = try FileSettingsStore(directory: directory.url)
                #expect(await store.bookMemory(for: book) == memory)
            }
        }
        try await group.waitForAll()
    }

    let reopened = try FileSettingsStore(directory: directory.url)
    #expect(await reopened.bookMemory(for: book) == memory)
}

@Test func concurrentDocumentUpdatesDoNotLoseChanges() async throws {
    let directory = try SettingsDirectory()
    let document = try JSONDocumentStore(fileURL: directory.url.appending(path: "counter.json"), version: 1, defaultValue: 0)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<100 { group.addTask { try await document.update { $0 += 1 } } }
        try await group.waitForAll()
    }
    #expect(document.value() == 100)
}

@Test func sigkillDuringSettingsWritesLeavesACompleteDocument() async throws {
    let directory = try SettingsDirectory()
    let executable = Bundle(for: SettingsBundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "mvtest-writer")
    #expect(FileManager.default.isExecutableFile(atPath: executable.path))
    let process = Process()
    process.executableURL = executable
    process.arguments = ["settings", directory.url.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
    }
    let file = directory.url.appending(path: "settings.json")
    try await settingsWait(timeout: .seconds(5)) { FileManager.default.fileExists(atPath: file.path) }
    try await Task.sleep(for: .milliseconds(30))
    #expect(process.isRunning)
    #expect(kill(process.processIdentifier, SIGKILL) == 0)
    process.waitUntilExit()
    #expect(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
    let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(envelope["version"] as? Int == 1)
    let value = try #require(envelope["value"])
    let global = try JSONDecoder().decode(GlobalSettings.self, from: JSONSerialization.data(withJSONObject: value))
    #expect(global.maxDecodeLongSide > 8192)
    #expect(global.defaultBook.fixedScale == Double(global.maxDecodeLongSide - 8192))
    #expect(await (try FileSettingsStore(directory: directory.url)).global() == global)
}

private struct SettingsEnvelope<Value: Encodable>: Encodable { var version: Int; var value: Value }

private func writeSettingsDocument<Value: Encodable>(_ value: Value, to file: URL, version: Int = 1) throws {
    try JSONEncoder().encode(SettingsEnvelope(version: version, value: value)).write(to: file, options: .atomic)
}

private func settingsWait(timeout: Duration = .seconds(1), _ condition: @Sendable () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while try await !condition() {
        guard ContinuousClock.now < deadline else { throw SettingsTestError.timeout }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private enum SettingsTestError: Error { case timeout }
private final class SettingsBundleMarker: NSObject {}

private final class ChangeRecorder<Change: Sendable>: Sendable {
    private let storage = Mutex<[Change]>([])
    private let task = Mutex<Task<Void, Never>?>(nil)
    var values: [Change] { storage.withLock { $0 } }
    init(_ stream: AsyncStream<Change>) {
        let task = Task { [weak self] in
            for await change in stream { self?.storage.withLock { $0.append(change) } }
        }
        self.task.withLock { $0 = task }
    }
    func cancel() { task.withLock { $0?.cancel() } }
}

private final class SettingsDirectory: Sendable {
    let url: URL
    init() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        url = root.appending(path: "build/stage-1-work/settings-tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Test("C1.1 旧设置缺 appearance 时安静使用默认外观")
func legacySettingsUseDefaultAppearanceWithoutWarning() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default)) as? [String: Any])
    legacy.removeValue(forKey: "appearance")
    let data = try JSONSerialization.data(withJSONObject: ["version": 1, "value": legacy])
    try data.write(to: file)
    let direct = try JSONDecoder().decode(GlobalSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(direct.appearance == .default)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    #expect(await store.global().appearance == .default)
    #expect(try Data(contentsOf: file) == data)
    try await store.updateGlobal { $0.appearance = .default }
    try await settingsWait { events.values.contains(.global) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })
}

@Test("C1.2 外观子字段缺省逐层取默认且无缺字段提示", arguments: [
    #"{}"#,
    #"{"window":{"keepOnTop":true}}"#,
    #"{"fonts":{"panels":{},"overlays":{"family":"Helvetica"},"menus":{"size":18}}}"#,
])
func partialAppearanceFieldsUseDefaultsWithoutWarning(_ json: String) async throws {
    let appearance = try JSONDecoder().decode(AppearanceSettings.self, from: Data(json.utf8))
    #expect(appearance.mode == .system)
    #expect(appearance.accent == .clay)
    #expect(appearance.window.titleBar == .shown)
    #expect(appearance.window.opacity == 1)
    #expect(appearance.window.keepOnTop == json.contains("keepOnTop"))
    if json.contains("fonts") {
        #expect(appearance.fonts[.panels] == FontSpec())
        #expect(appearance.fonts[.overlays] == FontSpec(family: "Helvetica"))
        #expect(appearance.fonts[.menus] == FontSpec(size: 18))
    } else { #expect(appearance.fonts.isEmpty) }

    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var global = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default)) as? [String: Any])
    global["appearance"] = try JSONSerialization.jsonObject(with: Data(json.utf8))
    try JSONSerialization.data(withJSONObject: ["version": 1, "value": global]).write(to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    #expect(await store.global().appearance == appearance)
    try await store.updateGlobal { $0.maxDecodeLongSide = 4096 }
    try await settingsWait { events.values.contains(.global) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })
}

@Test("C1.3 无效外观报 fileError 并保留上一份设置", arguments: [
    #"{"window":{"opacity":0.2}}"#,
    #"{"window":{"opacity":1.1}}"#,
    #"{"fonts":{"panels":{"size":40}}}"#,
    #"{"fonts":{"panels":{"size":7}}}"#,
    #"{"mode":"unknown"}"#,
    #"{"accent":"unknown"}"#,
    #"{"window":{"titleBar":"unknown"}}"#,
])
func invalidAppearanceReportsErrorAndKeepsLastGoodSettings(_ json: String) async throws {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(AppearanceSettings.self, from: Data(json.utf8))
    }
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var good = GlobalSettings.default
    good.appearance.mode = .dark
    try writeSettingsDocument(good, to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    var invalid = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
    invalid["appearance"] = try JSONSerialization.jsonObject(with: Data(json.utf8))
    try JSONSerialization.data(withJSONObject: ["version": 1, "value": invalid]).write(to: file, options: .atomic)
    try await settingsWait {
        events.values.contains { if case let .fileError(name, _) = $0 { name == "settings.json" } else { false } }
    }
    #expect(await store.global() == good)
}

@Test("C1.4 updateGlobal 持久化全部外观字段且字体使用具名对象键")
func appearanceUpdatesRoundTripWithNamedFontKeys() async throws {
    let directory = try SettingsDirectory()
    let store = try FileSettingsStore(directory: directory.url)
    let appearance = AppearanceSettings(mode: .light, accent: .system, fonts: [
        .panels: FontSpec(family: "Helvetica", size: 8),
        .overlays: FontSpec(size: 32),
        .menus: FontSpec(family: "Menlo"),
    ], window: WindowAppearance(titleBar: .borderless, keepOnTop: true, opacity: 0.3))
    try await store.updateGlobal { $0.appearance = appearance }
    let reopened = try FileSettingsStore(directory: directory.url)
    #expect(await reopened.global().appearance == appearance)
    let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: directory.url.appending(path: "settings.json"))) as? [String: Any])
    let value = try #require(envelope["value"] as? [String: Any])
    let encodedAppearance = try #require(value["appearance"] as? [String: Any])
    let fonts = try #require(encodedAppearance["fonts"] as? [String: Any])
    #expect(Set(fonts.keys) == ["panels", "overlays", "menus"])
    #expect((fonts["panels"] as? [String: Any])?["family"] as? String == "Helvetica")
    #expect((fonts["overlays"] as? [String: Any])?["size"] as? Double == 32)
    #expect(try JSONDecoder().decode(WindowAppearance.self, from: Data(#"{"opacity":1}"#.utf8)).opacity == 1)
}

@Test func relocateBookMemoryKeepsDestinationAndPersists() async throws {
    let directory = try SettingsDirectory()
    let old = Location(root: .local, layers: [["book"]]), target = Location(root: .local, layers: [["renamed"]])
    let store = try FileSettingsStore(directory: directory.url)
    let memory = BookMemory(book: old, settings: BookSettings(pageMode: .double), lastPage: old.appending("3.jpg"), lastPageIndex: 2)
    await store.saveBookMemory(memory)
    let destination = BookMemory(book: target, lastPageIndex: 99)
    await store.saveBookMemory(destination)
    await store.relocateBookMemory(from: old, to: target)
    #expect(await store.bookMemory(for: old) == nil)
    let relocated = await store.bookMemory(for: target)
    #expect(relocated == destination)
    try await store.flush()
    let reopened = try FileSettingsStore(directory: directory.url)
    #expect(await reopened.bookMemory(for: old) == nil)
    #expect(await reopened.bookMemory(for: target) == relocated)
}

@Test("C1.19 未打开的目录书、压缩包及虚拟书的上次页按前缀迁移并落盘")
func prefixMemoryRelocationIncludesUnopenedBooksAndVirtualPages() async throws {
    let directory = try SettingsDirectory()
    let source = Location(root: .local, layers: [["old"]])
    let target = Location(root: .local, layers: [["new"]])
    let folder = source.appending("folder")
    let archive = source.appending("book.zip")
    let nestedPage = Location(root: .local, layers: [["old", "book.zip"], ["inner.zip"], ["3.jpg"]])
    let virtual = Location.playlist(UUID())
    let memories = [
        BookMemory(book: folder, settings: BookSettings(pageMode: .double, scaleMode: .fitWidth), lastPage: folder.appending("3.jpg"), lastPageIndex: 2),
        BookMemory(book: archive, settings: BookSettings(pageMode: .single, scaleMode: .fitHeight), lastPage: nestedPage, lastPageIndex: 2),
        BookMemory(book: virtual, lastPage: folder.appending("3.jpg"), lastPageIndex: 7),
    ]
    let store = try FileSettingsStore(directory: directory.url)
    for memory in memories { await store.saveBookMemory(memory) }
    await store.relocateBookMemory(from: source, to: target)
    let newFolder = target.appending("folder"), newArchive = target.appending("book.zip")
    #expect(await store.bookMemory(for: folder) == nil)
    #expect(await store.bookMemory(for: archive) == nil)
    #expect(await store.bookMemory(for: newFolder)?.settings == memories[0].settings)
    #expect(await store.bookMemory(for: newFolder)?.lastPage == newFolder.appending("3.jpg"))
    #expect(await store.bookMemory(for: newArchive)?.settings == memories[1].settings)
    #expect(await store.bookMemory(for: newArchive)?.lastPage == Location(root: .local, layers: [["new", "book.zip"], ["inner.zip"], ["3.jpg"]]))
    #expect(await store.bookMemory(for: virtual)?.lastPage == newFolder.appending("3.jpg"))
    #expect(await store.bookMemory(for: virtual)?.lastPageIndex == 7)
    try await store.flush()
    let reopened = try FileSettingsStore(directory: directory.url)
    for book in [newFolder, newArchive, virtual] {
        let expected = await store.bookMemory(for: book)
        #expect(await reopened.bookMemory(for: book) == expected)
    }
    #expect(await reopened.bookMemory(for: folder) == nil)
}

@Test("C1.12 旧设置缺历史上限时安静补 1000")
func legacyGlobalSettingsUseHistoryLimitWithoutWarning() async throws {
    let directory = try SettingsDirectory()
    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default)) as? [String: Any])
    legacy.removeValue(forKey: "historyLimit")
    let data = try JSONSerialization.data(withJSONObject: legacy)
    #expect(try JSONDecoder().decode(GlobalSettings.self, from: data).historyLimit == 1000)
    let file = directory.url.appending(path: "settings.json")
    try JSONSerialization.data(withJSONObject: ["version": 1, "value": legacy]).write(to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    #expect(await store.global().historyLimit == 1000)
    try await store.updateGlobal { $0.historyLimit = 500 }
    try await settingsWait { events.values.contains(.global) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })
    #expect(await (try FileSettingsStore(directory: directory.url)).global().historyLimit == 500)
}

@Test("C1.12 非正历史上限报告配置错误并保留上一份", arguments: [0, -1])
func nonPositiveHistoryLimitsKeepLastGoodSettings(_ limit: Int) async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var global = GlobalSettings.default
    global.historyLimit = 250
    try writeSettingsDocument(global, to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    global.historyLimit = limit
    try writeSettingsDocument(global, to: file)
    try await settingsWait { events.values.contains { if case let .fileError(_, message) = $0 { message.contains("historyLimit") } else { false } } }
    #expect(await store.global().historyLimit == 250)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(GlobalSettings.self, from: JSONEncoder().encode(global)) }
}

@Test func legacyGlobalSettingsUseFileOperationDefaultsAndPersistThem() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    let original = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default)) as! [String: Any]
    var old = original
    old.removeValue(forKey: "fileOperations")
    let oldData = try JSONSerialization.data(withJSONObject: old)
    #expect(try JSONDecoder().decode(GlobalSettings.self, from: oldData).fileOperations == .default)
    let envelope: [String: Any] = ["version": 1, "value": old]
    try JSONSerialization.data(withJSONObject: envelope).write(to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    #expect(await store.global().fileOperations == FileOperationSettings(nameConflict: .appendNumber, classifyMode: .move, classifyTargets: []))
    try await store.updateGlobal { $0.fileOperations.classifyMode = .copy }
    try await settingsWait { events.values.contains(.global) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })
    let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let value = try #require(saved["value"] as? [String: Any])
    let operationSettings = try #require(value["fileOperations"] as? [String: Any])
    #expect(operationSettings["classifyMode"] as? String == "copy")
    #expect(operationSettings["nameConflict"] as? String == "appendNumber")
    #expect((operationSettings["classifyTargets"] as? [Any])?.isEmpty == true)
}

@Test("C1.1 路径规则与书记忆里的 effects 与 background 按全局 ⊕ 规则 ⊕ 书记忆合并")
func effectsAndBackgroundResolveAcrossGlobalRulesAndMemory() async throws {
    let directory = try SettingsDirectory()
    let outer = Location(root: .local, layers: [["Comics"]])
    let inner = outer.appending("Author")
    let book = inner.appending("vol1.zip")

    let globalEffects = EffectChain(effects: [.colorAdjust(ColorAdjust(brightness: 0.1))])
    let ruleEffects = EffectChain(effects: [.colorAdjust(ColorAdjust(contrast: 0.2, gamma: 1.2))])
    let customBackground = ViewerBackground.custom(red: 0.15, green: 0.2, blue: 0.25)

    var global = GlobalSettings.default
    global.defaultBook.effects = globalEffects
    global.defaultBook.background = .gray
    try writeSettingsDocument(global, to: directory.url.appending(path: "settings.json"))

    let rules = [
        PathRule(name: "外层", prefix: outer, settings: BookSettings(effects: ruleEffects, background: .black)),
        PathRule(name: "内层", prefix: inner, settings: BookSettings(background: customBackground)),
    ]
    try writeSettingsDocument(rules, to: directory.url.appending(path: "path-rules.json"))

    let store = try FileSettingsStore(directory: directory.url)
    let fromRules = await store.resolve(for: book)
    #expect(fromRules.effects == ruleEffects)
    #expect(fromRules.background == customBackground)

    let memoryEffects = EffectChain(effects: [.colorAdjust(ColorAdjust(saturation: -0.5))])
    await store.saveBookMemory(BookMemory(book: book, settings: BookSettings(effects: memoryEffects)))
    let fromMemory = await store.resolve(for: book)
    #expect(fromMemory.effects == memoryEffects)
    #expect(fromMemory.background == customBackground)
    try await store.flush()

    let reopened = try FileSettingsStore(directory: directory.url)
    #expect(await reopened.resolve(for: book) == fromMemory)
}

@Test("C1.2 旧版 settings.json 缺 effects/background 安静补默认，旧版书记忆 blob 正常解码")
func legacySettingsAndBookMemoryDecodeWithoutEffectsOrBackground() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "settings.json")
    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings.default)) as? [String: Any])
    var defaultBook = try #require(legacy["defaultBook"] as? [String: Any])
    defaultBook.removeValue(forKey: "effects")
    defaultBook.removeValue(forKey: "background")
    legacy["defaultBook"] = defaultBook

    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
    let direct = try JSONDecoder().decode(GlobalSettings.self, from: legacyData)
    #expect(direct.defaultBook.effects == .empty)
    #expect(direct.defaultBook.background == .auto)

    try JSONSerialization.data(withJSONObject: ["version": 1, "value": legacy]).write(to: file)
    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }
    #expect(await store.global().defaultBook.effects == .empty)
    #expect(await store.global().defaultBook.background == .auto)
    try await store.updateGlobal { $0.defaultBook.background = .white }
    try await settingsWait { events.values.contains(.global) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })

    // 旧版书记忆 blob（不含 effects、background 字段）
    let book = Location(root: .local, layers: [["legacy", "book.zip"]])
    let legacyMemoryJSON = Data("""
    {"book":\(String(decoding: try JSONEncoder().encode(book), as: UTF8.self)),"settings":{"pageMode":"double"},"lastPageIndex":5,"openedAt":0}
    """.utf8)
    let decodedMemory = try JSONDecoder().decode(BookMemory.self, from: legacyMemoryJSON)
    #expect(decodedMemory.book == book)
    #expect(decodedMemory.settings.pageMode == .double)
    #expect(decodedMemory.settings.effects == nil)
    #expect(decodedMemory.settings.background == nil)
    #expect(decodedMemory.lastPageIndex == 5)
}

@Test("C1.6 profiles.json 不存在时返回空列表且不产生 fileError")
func missingProfilesFileReturnsEmptyWithoutError() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "profiles.json")
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let store = try FileSettingsStore(directory: directory.url)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }

    #expect(await store.profiles().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let profile = DisplayProfile(name: "默认夜景", settings: BookSettings(background: .black))
    try await store.updateProfiles { $0.append(profile) }
    try await settingsWait { events.values.contains(.profiles) }
    #expect(!events.values.contains { if case .fileError = $0 { true } else { false } })
    #expect(await store.profiles() == [profile])

    let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(envelope["version"] as? Int == 1)
    #expect(await (try FileSettingsStore(directory: directory.url)).profiles() == [profile])
}

@Test("C1.5 外部改坏 profiles.json 保留上一份并报错，改回合法后恢复且清除错误")
func externalProfilesReloadErrorAndRecovery() async throws {
    let directory = try SettingsDirectory()
    let file = directory.url.appending(path: "profiles.json")
    let initial = [DisplayProfile(name: "初始配置", settings: BookSettings(pageMode: .double, background: .black))]
    try writeSettingsDocument(initial, to: file)

    let store = try FileSettingsStore(directory: directory.url)
    #expect(await store.profiles() == initial)
    let events = ChangeRecorder(store.changes())
    defer { events.cancel() }

    // 外部改坏 profiles.json
    try Data("{ broken json".utf8).write(to: file, options: .atomic)
    try await settingsWait(timeout: .seconds(1)) {
        events.values.contains { if case let .fileError(name, _) = $0 { name == "profiles.json" } else { false } }
    }
    #expect(await store.profiles() == initial)

    // 外部改回合法 JSON
    let recovered = [DisplayProfile(name: "新配置", settings: BookSettings(scaleMode: .fitWidth, background: .gray))]
    let beforeRecovery = events.values.count
    try writeSettingsDocument(recovered, to: file)
    try await settingsWait(timeout: .seconds(1)) {
        events.values.dropFirst(beforeRecovery).contains(.profiles)
    }
    #expect(await store.profiles() == recovered)

    // 验证错误已清除：新订阅者不会收到旧的 profiles.json fileError
    let postRecoveryEvents = ChangeRecorder(store.changes())
    defer { postRecoveryEvents.cancel() }
    try await store.updateProfiles { $0[0].name = "新配置2" }
    try await settingsWait { postRecoveryEvents.values.contains(.profiles) }
    #expect(!postRecoveryEvents.values.contains { if case .fileError = $0 { true } else { false } })
}
