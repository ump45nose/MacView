import ArgumentParser
import Foundation
import MVArchive
import MVFoundation
import MVIO
import MVLibraryData

struct LibraryCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "library",
        abstract: "资料库夹具与性能基准。",
        subcommands: [LibrarySeedPlaylist.self, LibraryBenchCommand.self]
    )
}

struct LibraryBenchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "bench", abstract: "测量 3000 项播放列表读取与批量移动延迟（红线 50 ms）。")

    @Option(help: "播放列表项数。") var count = 3000
    @Option(help: "单次移动的项数。") var moveCount = 100
    @Option(help: "测量轮数。") var repetitions = 5
    @Option(name: .shortAndLong, help: "JSON 输出路径。") var output: String?

    struct Result: Encodable {
        var finishedAt: Date
        var count: Int
        var moveCount: Int
        var readMilliseconds: Summary?
        var moveMilliseconds: Summary?
        var limitMilliseconds: Double
        var passed: Bool
    }

    func validate() throws {
        guard count > 0, moveCount > 0, moveCount <= count, repetitions > 0 else {
            throw ValidationError("count、move-count、repetitions 必须大于 0，且 move-count 不超过 count。")
        }
    }

    func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mvbench-library-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteLibraryStore(databaseURL: root.appending(path: "library.sqlite"), historyLimit: 1000)
        let playlist = try await store.createPlaylist(named: "bench-\(count)")
        let base = Location(root: .local, layers: [["library-bench"]])
        let entries = (0..<count).map { index -> Entry in
            let name = String(format: "%04d.jpg", index)
            return Entry(identity: ContentIdentity(location: base.appending(name), size: 100, modificationNanos: 1), name: name, kind: .image)
        }
        _ = try await store.addItems(entries, to: playlist)
        let clock = ContinuousClock()
        var reads: [Double] = []
        var moves: [Double] = []
        for _ in 0..<repetitions {
            let readStart = clock.now
            let loaded = try await store.items(of: playlist)
            reads.append(readStart.duration(to: clock.now).milliseconds)
            guard loaded.count == count else { throw ValidationFailure("读取项数不符：\(loaded.count)") }
            let moving = Array(loaded.prefix(moveCount)).map(\.location)
            let moveStart = clock.now
            try await store.moveItems(moving, in: playlist, to: count - moveCount)
            moves.append(moveStart.duration(to: clock.now).milliseconds)
        }
        let limit = 50.0
        let readSummary = Summary(reads)
        let moveSummary = Summary(moves)
        let passed = (readSummary?.p95 ?? .infinity) <= limit && (moveSummary?.p95 ?? .infinity) <= limit
        progress(String(format: "3000 项读取 P95 %.2f ms，移动 %d 项 P95 %.2f ms（红线 %.0f ms）", readSummary?.p95 ?? 0, moveCount, moveSummary?.p95 ?? 0, limit))
        try JSONReport.write(
            Result(finishedAt: Date(), count: count, moveCount: moveCount, readMilliseconds: readSummary, moveMilliseconds: moveSummary, limitMilliseconds: limit, passed: passed),
            to: output
        )
    }
}

struct LibrarySeedPlaylist: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "seed-playlist", abstract: "从目录及压缩包收集媒体，写入指定项数的播放列表。")
    @Option(help: "MacView 支持目录。") var support: String
    @Option(help: "播放列表名称。") var name: String
    @Option(help: "不重复的媒体项数量。") var count: Int
    @Option(help: "夹具目录（递归枚举压缩包）。") var from: String

    func run() async throws {
        let result = try await Self.seed(support: URL(fileURLWithPath: support), name: name, count: count, from: URL(fileURLWithPath: from))
        try JSONReport.write(result, to: nil)
    }

    struct Result: Encodable { let id: UUID; let name: String; let count: Int }

    static func seed(support: URL, name: String, count: Int, from source: URL) async throws -> Result {
        guard count > 0 else { throw ValidationError("count 必须为正数") }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError("name 不能为空") }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        // 本命令自己的解包租约目录；不触碰 App 的缓存，也不会清空用户指定的夹具目录。
        let extract = support.appending(path: ".seed-extract-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: extract) }
        let scheduler = IOScheduler(configuration: IOConfiguration(helperExecutable: nil))
        defer { scheduler.shutdown() }
        let sources = FileSourceRegistry(scheduler: scheduler)
        sources.register(try ArchiveProvider(fileSystem: sources.fileSystem, extractDirectory: extract))
        let root = try await sources.location(for: source)
        var queue = [root], cursor = 0, entries: [Entry] = [], visited: Set<Location> = []
        while cursor < queue.count, entries.count < count {
            let container = queue[cursor]
            cursor += 1
            guard visited.insert(container).inserted else { continue }
            var children: [Entry] = []
            let provider = try sources.provider(for: container)
            for try await batch in provider.children(of: container, priority: .background) { children += batch }
            entriesLoop: for entry in children.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                if entry.name.hasPrefix(".") { continue }
                switch entry.kind {
                case .directory, .archive: queue.append(entry.location)
                case .image, .video:
                    entries.append(entry)
                    if entries.count == count { break entriesLoop }
                case .other: break
                }
            }
        }
        guard entries.count == count else { throw ValidationError("夹具只有 \(entries.count) 项，需要 \(count) 项；未创建播放列表") }
        let store = try SQLiteLibraryStore(databaseURL: support.appending(path: "library.sqlite"), historyLimit: 1000)
        let id = try await store.createPlaylist(named: name)
        do {
            _ = try await store.addItems(entries, to: id)
            try await store.flush()
        } catch {
            try? await store.deletePlaylist(id)
            throw error
        }
        return Result(id: id, name: name, count: entries.count)
    }
}
