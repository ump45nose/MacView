import ArgumentParser
import Foundation
import MVCache
import MVFoundation
import MVIO
import MVMedia
import MVPipeline
import MVReading
import MVSettings
import MVTestSupport

/// 测量分页预解码后下一页帧命中 L1 缓存的延迟（P95 红线 8 ms）。
struct DisplayPrefetchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "display-prefetch", abstract: "测量分页预解码后下一页帧命中 L1 的延迟（P95 红线 8 ms）。")

    @Option(help: "翻页样本数。") var count = 100
    @Option(name: .shortAndLong, help: "JSON 输出路径。") var output: String?

    struct Result: Encodable {
        var finishedAt: Date
        var count: Int
        var hitMilliseconds: Summary?
        var limitMilliseconds: Double
        var passed: Bool
    }

    func validate() throws {
        guard count > 0 else { throw ValidationError("count 必须大于 0。") }
    }

    func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mvbench-display-prefetch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let bookDir = root.appending(path: "spread", directoryHint: .isDirectory)
        let cacheDir = root.appending(path: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bookDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sample = try Data(contentsOf: Fixtures.url("image/size/64x64.png"))
        for index in 0..<(count + 2) {
            try sample.write(to: bookDir.appending(path: String(format: "%03d.png", index)))
        }

        let scheduler = IOScheduler(configuration: IOConfiguration(helperExecutable: nil))
        let registry = FileSourceRegistry(scheduler: scheduler)
        let index = try CacheIndex(databaseURL: cacheDir.appending(path: "index.sqlite"))
        let directories = DirectoryCache(index: index)
        let metadata = MetadataIndex(index: index)
        let thumbnails = try DiskCache(tier: .thumbnails, cacheDirectory: cacheDir, budget: 32 << 20, index: index)
        let caches = PipelineCaches(
            raw: MemoryCache(budget: 32 << 20), decoded: MemoryCache(budget: 256 << 20),
            thumbnails: thumbnails, browse: nil, metadata: metadata,
            thumbnailMemory: MemoryCache(budget: 512 << 20), preload: MemoryCache(budget: 512 << 20)
        )
        let pipeline = FileImagePipeline(
            sources: registry, decoder: ImageDecoder(), caches: caches,
            configuration: PipelineConfiguration(thumbnailLongSide: 128, browseBounds: PixelSize(width: 320, height: 480))
        )
        defer { scheduler.shutdown() }

        var bookSettings = ResolvedBookSettings.default
        bookSettings.scaleMode = .fitWindow
        bookSettings.allowUpscale = true
        bookSettings.pageMode = .single
        bookSettings.firstPageSingle = true
        bookSettings.resample = .lanczos
        bookSettings.sharpen = 0
        var global = GlobalSettings.default
        global.defaultBook = bookSettings
        global.prefetch.currentBookPages = false
        global.prefetch.viewerReadAheadPages = 0
        global.prefetch.viewerDecodeFrames = 2
        global.maxDecodeLongSide = 8192

        let location = try await registry.location(for: bookDir)
        let session = await ReaderSession(
            loader: FileBookLoader(sources: registry, directories: directories, metadata: metadata, pipeline: pipeline),
            settings: MockSettingsStore(global: global),
            bookshelf: FileBookshelf(sources: registry, directories: directories),
            pipeline: pipeline
        )
        await session.open(location, at: nil)
        let pages = await session.book?.pages ?? []
        let frames = await session.frames
        let viewport = PixelSize(width: 40, height: 80)
        let settings = await session.settings
        await session.viewportChanged(viewport, backingScale: 1)

        var samples: [Double] = []
        samples.reserveCapacity(count)
        for idx in 0..<count {
            await session.go(.index(idx))
            let targets = PageFrameFit.fit(frame: frames[idx + 1], pages: pages, viewport: viewport, backingScale: 1, settings: settings)
                .displayTargets(settings: settings, maxDecodeLongSide: global.maxDecodeLongSide)
            guard let pair = targets.first else { throw ValidationFailure("第 \(idx) 页没有显示目标") }
            let identity = pages[pair.element.page].entry.identity
            let target = pair.target
            let key = identity.cacheKey + "|display|\(target.pixelSize.width)x\(target.pixelSize.height)|\(target.filter.rawValue)|\(target.sharpen.bitPattern)"
            try await waitUntilCached(caches.preload, key: key)
            let elapsed = try await Task.detached {
                let start = ContinuousClock.now
                var hit: Double?
                for try await image in pipeline.image(for: identity, target: target, allowOriginal: false, priority: .visible) {
                    if hit == nil, image.quality >= .exact { hit = start.duration(to: .now).milliseconds }
                }
                guard let hit else { throw ValidationFailure("第 \(idx) 页未交付精确尺寸") }
                return hit
            }.value
            samples.append(elapsed)
        }
        await pipeline.shutdown()

        let limit = 8.0
        let summary = Summary(samples)
        let passed = (summary?.p95 ?? .infinity) <= limit
        progress(String(format: "分页预解码 L1 命中：P50 %.2f ms，P95 %.2f ms，最大 %.2f ms（红线 %.0f ms）", summary?.p50 ?? 0, summary?.p95 ?? 0, summary?.max ?? 0, limit))
        try JSONReport.write(
            Result(finishedAt: Date(), count: count, hitMilliseconds: summary, limitMilliseconds: limit, passed: passed),
            to: output
        )
    }

    private func waitUntilCached(_ cache: MemoryCache<String, RenderedImage>, key: String) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let image = cache.value(for: key), image.quality >= .exact { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw ValidationFailure("等待预解码进入 L1 超时：\(key)")
    }
}
