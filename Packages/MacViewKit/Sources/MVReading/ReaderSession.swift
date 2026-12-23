import Foundation
import MVFoundation
import MVIO
import MVMedia
import MVPipeline
import MVSettings
import Observation
import os

/// 一个窗口或标签中的阅读会话；加载、设置订阅和预取均按会话取消。
@MainActor @Observable
public final class ReaderSession {
    public let id: SessionID
    public private(set) var book: Book?
    public private(set) var frames: [PageFrame] = []
    public private(set) var currentFrame = 0
    public private(set) var settings: ResolvedBookSettings = .default
    public private(set) var loadError: (any Error)?
    /// 每开始一轮加载（打开或重新载入书）递增。界面据此丢掉上一轮留下的页级失败记录，晚到的旧结果也不再记成失败。
    public private(set) var loadID = 0
    public var onBookOpened: (@MainActor (Location) -> Void)?
    public var onBoundaryReached: (@MainActor (NavigationDirection) -> Void)?
    /// 正在瀑布流或连续模式里临时看单张。不记入书，也不影响默认；`endPeek()` 回到原来的浏览方式。
    public private(set) var isPeeking = false
    public var isVirtualBook: Bool { book?.location.playlistID != nil }
    public private(set) var unavailablePages: Set<Location> = []

    /// 当前页的序号：分页模式下是当前页帧中阅读顺序靠前的一页，连续和瀑布模式下是可见区的第一页。书还没读到这一页时是书记忆中的序号。
    public var currentPage: Int { anchorIndex }
    /// 显示尺寸解码的长边上限，查看器和预解码用同一个值。
    public var maxDecodeLongSide: Int { global.maxDecodeLongSide }
    /// 切相邻书用的排序：书架面板回报的排序，没有书架面板时按名称。
    public var neighborSort: SortSpec { shelfSort ?? SortSpec(key: .name) }
    /// 最近一次 `go` 的时刻，用来统计翻页到上屏的用时。
    @ObservationIgnored public private(set) var lastMoveAt: ContinuousClock.Instant?

    private let loader: any BookLoader
    private let store: any SettingsStore
    private let bookshelf: any Bookshelf
    private let pipeline: any ImagePipeline
    @ObservationIgnored private var resolved: ResolvedBookSettings = .default
    /// 最近一次解析出的设置，未经“保持现状”处理；与新结果逐字段比较，只有真正改过的显示模式才作用到已打开的书。
    @ObservationIgnored private var base: ResolvedBookSettings = .default
    @ObservationIgnored private var bookLayer = BookSettings()
    /// 书层刚清除了显示模式，下一次重新解析要采用继承来的值。
    @ObservationIgnored private var inheritsDisplayMode = false
    /// 尚未写完的默认显示模式；按切换顺序写入，打开书之前先等它写完。
    @ObservationIgnored private var displayModeTask: Task<Void, Never>?
    @ObservationIgnored private var displayModeToken = 0
    private var global: GlobalSettings = .default
    @ObservationIgnored private var anchor: Location?
    @ObservationIgnored private var anchorIndex = 0
    @ObservationIgnored private var anchorPart: PagePart = .whole
    @ObservationIgnored private var visiblePages: Range<Int>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pendingBookOpened = false
    @ObservationIgnored private var openedAt = Date()
    @ObservationIgnored private var memory: BookMemory?
    @ObservationIgnored private var removedMetadata: [Location: ImageMetadata] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var playlistRevision: UInt64?
    @ObservationIgnored private var pendingPlaylistRevision: UInt64?
    @ObservationIgnored private var loadingFileChanges: [FileChange] = []
    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshingPages: Set<Location> = []
    @ObservationIgnored private var entryRecoveryTokens: [Location: UUID] = [:]
    /// 前端回报的设备像素。切书保留，直到下一次回报。
    @ObservationIgnored private var viewport: PixelSize?
    @ObservationIgnored private var backingScale = 1.0
    /// 书架面板回报的排序。切书保留，直到下一次回报。
    @ObservationIgnored private var shelfSort: SortSpec?
    /// 最近一次仍有效的相邻书页面与目录封面，并在当前书预取项之后。
    @ObservationIgnored private var adjacentItems: [PrefetchItem] = []
    @ObservationIgnored private var adjacentTask: Task<Void, Never>?
    /// 打开书、书架排序、全局或路径设置变化时递增。当前书重载不递增。
    @ObservationIgnored private var adjacentToken = 0

    public init(id: SessionID = SessionID(), loader: any BookLoader, settings: any SettingsStore, bookshelf: any Bookshelf, pipeline: any ImagePipeline) {
        self.id = id
        self.loader = loader
        self.store = settings
        self.bookshelf = bookshelf
        self.pipeline = pipeline
        let changes = settings.changes()
        settingsTask = Task { [weak self] in
            await self?.settingsChanged()
            for await change in changes {
                guard !Task.isCancelled else { return }
                switch change {
                case .global, .pathRules: await self?.settingsChanged()
                case .displayModeRemembered: await self?.settingsChanged(keepingDisplayMode: true)
                case .profiles, .fileError: break // SettingsStore 保留上一份可用配置。
                }
            }
        }
    }

    deinit {
        loadTask?.cancel()
        settingsTask?.cancel()
        saveTask?.cancel()
        refreshTask?.cancel()
        adjacentTask?.cancel()
        pipeline.cancelAll(session: id)
        if let memory {
            let store = store
            Task { await store.saveBookMemory(memory) }
        }
    }

    /// 加载结束后返回；枚举、排序和元数据的中间结果会持续更新可观察属性。
    public func open(_ location: Location, at page: Location?) async {
        generation += 1
        let current = generation
        loadTask?.cancel()
        playlistRevision = nil
        pendingPlaylistRevision = nil
        loadingFileChanges.removeAll()
        saveTask?.cancel()
        refreshTask?.cancel()
        refreshingPages.removeAll()
        entryRecoveryTokens.removeAll()
        cancelAdjacent()
        pipeline.cancelAll(session: id)
        if let memory { await store.saveBookMemory(memory) }
        await displayModeTask?.value
        if location.playlistID == nil { await bookshelf.rememberBook(location) }
        let remembered = await store.bookMemory(for: location)
        let resolved = await store.resolve(for: location)
        let global = await store.global()
        guard current == generation else { return }
        self.resolved = resolved
        base = resolved
        self.global = global
        // 空窗口里改过的设置带进第一本书，书自己记过的优先。
        var layer = book == nil ? bookLayer : BookSettings()
        if let settings = remembered?.settings { layer.merge(settings) }
        bookLayer = layer
        inheritsDisplayMode = false
        isPeeking = false
        settings = effectiveSettings()
        seedRandomOrder()
        openedAt = Date()
        loadID = current
        book = Book(location: location)
        pendingBookOpened = true
        removedMetadata.removeAll()
        unavailablePages.removeAll()
        frames = []
        currentFrame = 0
        anchor = page ?? remembered?.lastPage
        anchorIndex = page == nil ? remembered?.lastPageIndex ?? 0 : 0
        anchorPart = .whole
        visiblePages = nil
        loadError = nil
        memory = nil
        restartAdjacent()
        let stream = loader.load(location, settings: settings, startingAt: anchor)
        let task = loading(stream, generation: current)
        loadTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if current == generation { loadTask = nil }
    }

    /// 将文件操作的一批变更反映到当前页和当前书。
    public func applyFileChanges(_ changes: [FileChange]) {
        guard let currentBook = book else { return }
        if isVirtualBook { applyVirtualFileChanges(changes); return }
        for change in changes {
            switch change {
            case let .removed(location) where currentBook.location.hasPrefix(location):
                openAfterRemoval(book: currentBook.location, removed: location)
                return
            case let .moved(from, to) where currentBook.location.hasPrefix(from):
                if from.parent == to.location.parent,
                   let newBook = Self.rebased(currentBook.location, from: from, to: to.location) {
                    let page = anchor.flatMap { Self.rebased($0, from: from, to: to.location) }
                    // 组合根已迁移记忆，避免 open 把旧位置再写回。
                    saveTask?.cancel(); memory = nil
                    let current = generation
                    Task { [weak self] in
                        guard let self, self.generation == current else { return }
                        await self.open(newBook, at: page)
                    }
                } else {
                    if currentBook.location == from { saveTask?.cancel(); memory = nil }
                    openAfterRemoval(book: currentBook.location, removed: from)
                }
                return
            default: break
            }
        }
        var pages = currentBook.pages
        let oldIndex = anchorIndex
        var desiredAnchor = anchor
        var pending: [Entry] = []
        var changed = false
        var rewritten = false
        func remove(_ location: Location) {
            for page in pages where page.id.hasPrefix(location) {
                changed = true
                if let metadata = page.metadata {
                    if removedMetadata.count >= 256, let oldest = removedMetadata.keys.first { removedMetadata.removeValue(forKey: oldest) }
                    removedMetadata[page.id] = metadata
                }
            }
            if let current = desiredAnchor, current.hasPrefix(location) { desiredAnchor = nil }
            pages.removeAll { $0.id.hasPrefix(location) }
        }
        func add(_ entry: Entry) {
            guard ReadingListing.isVisible(entry), entry.kind == .image || entry.kind == .video,
                  belongsToBook(entry.location, book: currentBook.location, pages: pages) else { return }
            guard !pages.contains(where: { $0.id == entry.location }) else { return }
            let metadata = removedMetadata.removeValue(forKey: entry.location)
            changed = true
            pages.append(Page(entry: entry, metadata: metadata))
            if metadata == nil { pending.append(entry) }
        }
        for change in changes {
            switch change {
            case let .added(entry): add(entry)
            case let .removed(location): remove(location)
            case let .moved(from, to):
                let matching = pages.filter { $0.id.hasPrefix(from) }
                if matching.isEmpty { add(to); continue }
                let previousAnchor = desiredAnchor
                remove(from)
                for page in matching {
                    guard let destination = Self.rebased(page.id, from: from, to: to.location) else { continue }
                    var entry = page.entry
                    entry.identity.location = destination
                    if page.id == from { entry = to }
                    guard ReadingListing.isVisible(entry), entry.kind == .image || entry.kind == .video,
                          belongsToBook(destination, book: currentBook.location, pages: pages) else { continue }
                    pages.append(Page(entry: entry, metadata: page.metadata))
                    removedMetadata.removeValue(forKey: page.id)
                    if previousAnchor == page.id { desiredAnchor = destination }
                }
            case let .rewritten(entry, _, metadata):
                if let index = pages.firstIndex(where: { $0.id == entry.location }) {
                    pages[index].entry = entry
                    pages[index].metadata = metadata
                    rewritten = true
                }
            }
        }
        guard changed || rewritten else { return }
        if !changed {
            book?.pages = pages
            return
        }
        pages.sort { ReadingOrder.compare($0.entry, $1.entry, by: settings.sort) == .orderedAscending }
        book?.pages = pages
        anchor = desiredAnchor
        anchorIndex = oldIndex
        if pages.isEmpty { anchorIndex = 0; anchor = nil }
        layoutFrames(); remember(); prefetch()
        let current = generation
        for entry in pending {
            Task { [weak self, pipeline] in
                guard let metadata = try? await pipeline.metadata(for: entry.identity, priority: .book),
                      let self, self.generation == current,
                      self.book?.pages.contains(where: { $0.entry.identity == entry.identity }) == true else { return }
                self.apply(.metadata([entry.location: metadata]))
            }
        }
    }

    /// 虚拟书保留列表中的项，文件变更只更新其位置、身份和可用状态。
    private func applyVirtualFileChanges(_ changes: [FileChange], recordLoadingChanges: Bool = true) {
        guard var pages = book?.pages else { return }
        if recordLoadingChanges, loadTask != nil { loadingFileChanges.append(contentsOf: changes) }
        var pending: [Entry] = []
        var recovering: Set<Location> = []
        var needsValidation: Set<Location> = []
        var structuralChange = false
        var rewritten = false
        for change in changes {
            switch change {
            case let .removed(location):
                structuralChange = true
                pending.removeAll { $0.location.hasPrefix(location) }
                recovering = recovering.filter { !$0.hasPrefix(location) }
                needsValidation = needsValidation.filter { !$0.hasPrefix(location) }
                for page in pages where page.id.hasPrefix(location) {
                    unavailablePages.insert(page.id)
                    refreshingPages.remove(page.id)
                    entryRecoveryTokens.removeValue(forKey: page.id)
                }
            case let .moved(from, to):
                structuralChange = true
                if let anchor, let destination = Self.rebased(anchor, from: from, to: to.location) { self.anchor = destination }
                pending.removeAll { $0.location.hasPrefix(from) || $0.location.hasPrefix(to.location) }
                recovering = recovering.filter { !$0.hasPrefix(from) && !$0.hasPrefix(to.location) }
                needsValidation = needsValidation.filter { !$0.hasPrefix(from) && !$0.hasPrefix(to.location) }
                let moving = Set(pages.filter { $0.id.hasPrefix(from) }.map(\.id))
                let existing = Set(pages.map(\.id)).subtracting(moving)
                pages = pages.compactMap { page in
                    var result = page
                    if moving.contains(page.id), let destination = Self.rebased(page.id, from: from, to: to.location) {
                        let wasUnavailable = unavailablePages.remove(page.id) != nil
                        refreshingPages.remove(page.id)
                        entryRecoveryTokens.removeValue(forKey: page.id)
                        // 存储保留目标已存在的项，会话同步去掉迁来的重复项。
                        guard !existing.contains(destination) else { return nil }
                        result.entry.identity.location = destination
                        if page.id == from {
                            result.entry = to
                        }
                        if wasUnavailable {
                            unavailablePages.insert(destination)
                            // 只有移动的对象就是此页时，to 才是它的真实 Entry；目录子页仍是旧快照。
                            if page.id == from {
                                recovering.insert(destination)
                                pending.append(to)
                            } else { needsValidation.insert(destination) }
                        } else if result.metadata == nil { pending.append(result.entry) }
                    } else if page.id.hasPrefix(to.location) {
                        let recovered = unavailablePages.contains(page.id)
                        if page.id == to.location {
                            refreshingPages.remove(page.id)
                            result.entry = to
                            if !recovered { result.metadata = nil }
                            pending.append(to)
                            if recovered { recovering.insert(page.id) }
                        } else if recovered { needsValidation.insert(page.id) }
                    }
                    return result
                }
            case let .rewritten(entry, _, metadata):
                for index in pages.indices where pages[index].id == entry.location {
                    pages[index].entry = entry
                    pages[index].metadata = metadata
                    rewritten = true
                }
            case .added: break
            }
        }
        guard structuralChange || rewritten else { return }
        book?.pages = pages
        if !structuralChange { return }
        unavailablePages.formIntersection(Set(pages.map(\.id)))
        let recoveryTokens = Dictionary(uniqueKeysWithValues: recovering.map { ($0, UUID()) })
        entryRecoveryTokens.merge(recoveryTokens, uniquingKeysWith: { _, new in new })
        layoutFrames(); remember(); prefetch()
        refreshVirtualPages(needsValidation)
        let current = generation
        for entry in pending {
            let recoveryToken = recoveryTokens[entry.location]
            Task { [weak self, pipeline] in
                do {
                    let metadata = try await pipeline.metadata(for: entry.identity, priority: .visible)
                    if recoveryToken != nil {
                        _ = try await pipeline.thumbnail(for: entry.identity, maxPixel: 128, priority: .visible)
                    }
                    guard let self, self.generation == current,
                          self.book?.pages.contains(where: { $0.entry.identity == entry.identity }) == true else { return }
                    if let recoveryToken {
                        guard self.entryRecoveryTokens[entry.location] == recoveryToken else { return }
                        self.entryRecoveryTokens.removeValue(forKey: entry.location)
                        self.unavailablePages.remove(entry.location)
                    } else if self.unavailablePages.contains(entry.location) { return }
                    self.apply(.metadata([entry.location: metadata]))
                } catch {
                    guard let self, self.generation == current,
                          self.book?.pages.contains(where: { $0.entry.identity == entry.identity }) == true else { return }
                    if let recoveryToken, self.entryRecoveryTokens[entry.location] == recoveryToken {
                        self.entryRecoveryTokens.removeValue(forKey: entry.location)
                    }
                }
            }
        }
    }

    /// 前端的可用结果只发起重新校验，加载器确认后才解除占位。
    public func setAvailability(_ results: [Location: Availability]) {
        guard isVirtualBook, let pages = book?.pages else { return }
        let locations = Set(pages.map(\.id))
        var recovered: Set<Location> = []
        for (location, availability) in results where locations.contains(location) {
            switch availability {
            case .available:
                if unavailablePages.contains(location), !refreshingPages.contains(location), entryRecoveryTokens[location] == nil { recovered.insert(location) }
            case .missing, .volumeUnavailable:
                if loadTask != nil { loadingFileChanges.append(.removed(location)) }
                unavailablePages.insert(location)
                refreshingPages.remove(location)
                entryRecoveryTokens.removeValue(forKey: location)
            }
        }
        refreshVirtualPages(recovered)
        prefetch()
    }

    private func refreshVirtualPages(_ locations: Set<Location>) {
        guard !locations.isEmpty, let location = book?.location else { return }
        refreshingPages.formUnion(locations)
        let pending = refreshingPages
        let identities = Dictionary(uniqueKeysWithValues: (book?.pages ?? []).filter { pending.contains($0.id) }.map { ($0.id, $0.entry.identity) })
        refreshTask?.cancel()
        let current = generation
        let stream = loader.load(location, settings: settings, startingAt: anchor)
        refreshTask = Task { [weak self] in
            do {
                var refreshed: [Location: Page] = [:]
                var availability: [Location: Availability] = [:]
                for try await event in stream {
                    guard !Task.isCancelled, let self, self.generation == current else { return }
                    switch event {
                    case .playlistRevision: break
                    case let .appended(pages), let .sorted(pages):
                        for page in pages where pending.contains(page.id) { refreshed[page.id] = page }
                    case let .metadata(values):
                        for (location, metadata) in values { refreshed[location]?.metadata = metadata }
                    case let .availability(values):
                        availability.merge(values, uniquingKeysWith: { _, new in new })
                        for (location, value) in values where value != .available && pending.contains(location) && self.refreshingPages.contains(location) {
                            self.unavailablePages.insert(location)
                        }
                        self.prefetch()
                    }
                }
                guard !Task.isCancelled, let self, self.generation == current, var pages = self.book?.pages else { return }
                for index in pages.indices where pending.contains(pages[index].id) && self.refreshingPages.contains(pages[index].id) && identities[pages[index].id] == pages[index].entry.identity {
                    if let page = refreshed[pages[index].id] {
                        pages[index] = page
                        if availability[page.id] == .available { self.unavailablePages.remove(page.id) }
                    }
                }
                self.book?.pages = pages
                self.refreshingPages.subtract(pending)
                self.layoutFrames(); self.remember(); self.prefetch()
                self.refreshTask = nil
            } catch {
                guard !Task.isCancelled, let self, self.generation == current else { return }
                self.unavailablePages.formUnion(pending.intersection(self.refreshingPages))
                self.refreshingPages.subtract(pending)
                self.prefetch()
                self.refreshTask = nil
            }
        }
    }

    private func belongsToBook(_ location: Location, book: Location, pages: [Page]) -> Bool {
        guard location.hasPrefix(book), let parent = location.parent, let index = book.layers.indices.last else { return false }
        let relative = Array(location.layers[index].dropFirst(book.layers[index].count)) + location.layers.dropFirst(index + 1).flatMap { $0 }
        guard !relative.contains(where: { $0.hasPrefix(".") }) else { return false }
        if parent == book { return true }
        guard settings.recursion.enabled else { return pages.contains { $0.id.parent == parent } }
        let base = book.layers.reduce(0) { $0 + $1.count }
        let depth = parent.layers.reduce(0) { $0 + $1.count } - base
        return depth >= 0 && depth <= settings.recursion.maxDepth
    }

    private static func rebased(_ location: Location, from source: Location, to target: Location) -> Location? {
        guard location.hasPrefix(source), let index = source.layers.indices.last, !target.layers.isEmpty else { return nil }
        var layers = target.layers
        layers[layers.count - 1] += location.layers[index].dropFirst(source.layers[index].count)
        layers += location.layers.dropFirst(index + 1)
        return Location(root: target.root, layers: layers)
    }

    private func openAfterRemoval(book location: Location, removed: Location) {
        let current = generation
        let sort = neighborSort
        Task { [weak self] in
            let next = try? await self?.neighborBook(of: removed, .forward, sort: sort)
            guard let self, self.generation == current else { return }
            if let next { await self.open(next.location, at: nil) }
            else { self.loadError = IOError.notFound(location) }
        }
    }

    public func go(_ move: PageMove) {
        guard !frames.isEmpty, let book else { return }
        lastMoveAt = .now
        OSSignposter(category: .render).emitEvent("PageTurnCall")
        let boundary: NavigationDirection?
        switch move {
        case .nextFrame, .nextPage: boundary = currentFrame == frames.count - 1 ? .forward : nil
        case .previousFrame, .previousPage: boundary = currentFrame == 0 ? .backward : nil
        default: boundary = nil
        }
        if let boundary {
            // 帧翻页原先仍会保存和预取；保留这些操作，但不能改动双页帧内的锚点。
            switch move { case .nextFrame, .previousFrame: remember(); prefetch(); default: break }
            onBoundaryReached?(boundary)
            return
        }
        let target: Int?
        var pageTarget: Int?
        switch move {
        case .nextFrame: target = currentFrame + 1
        case .previousFrame: target = currentFrame - 1
        case .nextPage:
            pageTarget = (frames[currentFrame].elements.map(\.page).max() ?? anchorIndex) + 1
            target = frameIndex(containing: pageTarget!)
        case .previousPage:
            pageTarget = (frames[currentFrame].elements.map(\.page).min() ?? anchorIndex) - 1
            target = frameIndex(containing: pageTarget!)
        case .first: pageTarget = 0; target = 0
        case .last: pageTarget = book.pages.count - 1; target = frames.count - 1
        case let .index(page):
            pageTarget = min(max(page, 0), book.pages.count - 1)
            target = frameIndex(containing: pageTarget!)
        }
        guard let target else { return }
        currentFrame = min(max(target, 0), frames.count - 1)
        let element = frames[currentFrame].elements.first { $0.page == pageTarget } ?? readingFirst(in: frames[currentFrame])
        if let element {
            anchorIndex = element.page
            anchor = book.pages[element.page].id
            anchorPart = element.part
        }
        remember()
        prefetch()
    }

    /// 打开相邻的书，没有图片或视频的文件夹跳过不停，找不到时留在当前书。等到书加载完才返回；`willOpen` 在开始打开时调用，参数是跳过的文件夹数。
    @discardableResult
    public func openNeighborBook(
        _ direction: NavigationDirection, sort: SortSpec, willOpen: ((_ skipped: Int) -> Void)? = nil
    ) async -> NeighborOutcome {
        guard !isVirtualBook, book != nil else { return .noMore }
        let current = generation
        do {
            let neighbor = try await neighborBook(direction, sort: sort)
            // 查找途中用户可能已经打开了别的书。
            guard current == generation, !Task.isCancelled else { return .failed }
            guard let neighbor else { return .noMore }
            willOpen?(neighbor.skipped)
            await open(neighbor.location, at: nil)
            return .opened(skipped: neighbor.skipped)
        } catch {
            if current == generation, !Task.isCancelled, !(error is CancellationError) { loadError = error }
            return .failed
        }
    }

    /// 相邻的书，以及途中跳过了多少个没有图片或视频的文件夹。这个方向上没有可看的书时返回 nil。
    public func neighborBook(_ direction: NavigationDirection, sort: SortSpec) async throws -> (location: Location, skipped: Int)? {
        guard !isVirtualBook, let location = book?.location else { return nil }
        return try await neighborBook(of: location, direction, sort: sort)
    }

    private func neighborBook(of location: Location, _ direction: NavigationDirection, sort: SortSpec) async throws -> (location: Location, skipped: Int)? {
        guard let first = try await bookshelf.neighbor(of: location, direction, sort: sort) else { return nil }
        if try await hasPages(first) { return (first, 0) }
        guard let parent = first.parent, let books = try await Self.firstSorted(bookshelf.items(in: parent, sort: sort)),
              let index = books.firstIndex(where: { $0.location == first }) else { return nil }
        let rest = direction == .forward ? Array(books[(index + 1)...]) : books[..<index].reversed()
        for (offset, entry) in rest.enumerated() where try await hasPages(entry.location) {
            return (entry.location, offset + 1)
        }
        return nil
    }

    /// 文件夹里有没有可看的页，按它自己的设置（例如递归）判断，看到第一页就停。压缩包不探测；读取失败算有，打开后显示错误。
    private func hasPages(_ location: Location) async throws -> Bool {
        if case .archive = EntryKind(fileName: location.name) { return true }
        var settings = await store.resolve(for: location)
        if let remembered = await store.bookMemory(for: location)?.settings { settings = settings.applying(remembered) }
        do {
            for try await event in loader.load(location, settings: settings, startingAt: nil) {
                switch event {
                case let .appended(pages), let .sorted(pages): if !pages.isEmpty { return true }
                default: continue
                }
            }
            try Task.checkCancellation()
            return false
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return true
        }
    }

    public func update(_ change: (inout BookSettings) -> Void) {
        let layer = bookLayer
        change(&bookLayer)
        if bookLayer.browseMode != layer.browseMode { isPeeking = false }
        for field in Self.displayModeFields where field.isCleared(layer, bookLayer) { inheritsDisplayMode = true }
        settingsUpdated()
    }

    /// 用户在窗口里切换浏览方式、单双页或缩放：记在当前书上，也成为之后打开的书的默认。
    /// `change` 只看 `browseMode`、`pageMode`、`scaleMode`、`fixedScale`；没有打开书时只改默认。
    public func switchDisplayMode(_ change: BookSettings) {
        var mode = BookSettings(browseMode: change.browseMode, pageMode: change.pageMode, scaleMode: change.scaleMode, fixedScale: change.fixedScale)
        if mode.browseMode != nil { isPeeking = false }
        let current = resolved.applying(bookLayer)
        // 浏览方式与单双页、缩放模式与固定比例各是一组，成组记下，之后默认变化时这本书才不会只变一半。
        if mode.browseMode != nil || mode.pageMode != nil {
            mode.browseMode = mode.browseMode ?? current.browseMode
            mode.pageMode = mode.pageMode ?? current.pageMode
        }
        if mode.scaleMode != nil || mode.fixedScale != nil {
            mode.scaleMode = mode.scaleMode ?? current.scaleMode
            mode.fixedScale = mode.fixedScale ?? current.fixedScale
        }
        if book == nil { resolved = resolved.applying(mode) } else { bookLayer.merge(mode) }
        settingsUpdated()
        displayModeToken += 1
        let token = displayModeToken, earlier = displayModeTask, store = store, remembered = mode
        displayModeTask = Task { [weak self] in
            await earlier?.value
            do { try await store.rememberDisplayMode(remembered) }
            catch { Logger(category: "settings").error("记住显示模式失败：\(error.localizedDescription, privacy: .public)") }
            if let self, self.displayModeToken == token { self.displayModeTask = nil }
        }
    }

    /// 在瀑布流或连续模式里点开一张：临时用分页看，书和默认的浏览方式都不变。
    public func beginPeek() {
        guard settings.browseMode != .paged else { return }
        isPeeking = true
        settingsUpdated()
    }

    /// 回到点开之前的浏览方式，停在当前页。
    public func endPeek() {
        guard isPeeking else { return }
        isPeeking = false
        settingsUpdated()
    }

    private func effectiveSettings() -> ResolvedBookSettings {
        var value = resolved.applying(bookLayer)
        if value.browseMode == .paged { isPeeking = false }
        if isPeeking { value.browseMode = .paged }
        return value
    }

    private func settingsUpdated() {
        let previous = settings
        settings = effectiveSettings()
        if Self.onlyDisplayAppearanceChanged(from: previous, to: settings) {
            remember()
            return
        }
        seedRandomOrder()
        layoutFrames()
        remember()
        prefetch()
        if !isVirtualBook, previous.sort != settings.sort || previous.recursion != settings.recursion { reloadBook() }
    }

    /// 连续和瀑布模式由前端回报可见范围，当前页随可见区的第一页移动并写入书记忆。
    public func visibleRangeChanged(_ pages: Range<Int>) {
        visiblePages = pages
        if let book, settings.browseMode != .paged, book.pages.indices.contains(pages.lowerBound), pages.lowerBound != anchorIndex {
            anchorIndex = pages.lowerBound
            anchor = book.pages[pages.lowerBound].id
            anchorPart = .whole
            if let frame = frameIndex(containing: pages.lowerBound) { currentFrame = frame }
            remember()
        }
        prefetch()
    }

    /// 前端回报视口的设备像素和屏幕缩放倍率。记下后重新生成预取计划；没有回报之前不预解码到显示尺寸。
    public func viewportChanged(_ pixels: PixelSize, backingScale: Double) {
        viewport = pixels
        self.backingScale = backingScale
        prefetch()
    }

    /// 前端回报书架排序。没有回报之前不预取相邻书和封面；切书保留。
    public func shelfSortChanged(_ sort: SortSpec) {
        shelfSort = sort
        restartAdjacent()
    }

    /// 退出时立即保存最新快照，不等一秒去抖；数据库落盘由组合根随后执行。
    public func flush() async {
        saveTask?.cancel()
        saveTask = nil
        if let memory { await store.saveBookMemory(memory) }
        await displayModeTask?.value
    }

    private func apply(_ event: BookLoadEvent) {
        switch event {
        case .playlistRevision: return
        case let .appended(pages): book?.pages.append(contentsOf: pages)
        case let .sorted(pages):
            // 缓存后的第二次排序也先按位置身份定位；身份消失再回退到原序号。
            let known = Dictionary((book?.pages ?? []).compactMap { page in page.metadata.map { (page.entry.identity, $0) } }, uniquingKeysWith: { _, last in last })
            book?.pages = pages.map { page in var value = page; value.metadata = value.metadata ?? known[page.entry.identity]; return value }
            book?.isEnumerated = true
            unavailablePages.formIntersection(Set(pages.map(\.id)))
        case let .metadata(values):
            guard var pages = book?.pages else { return }
            for index in pages.indices { if let value = values[pages[index].id] { pages[index].metadata = value } }
            book?.pages = pages
        case let .availability(values):
            guard isVirtualBook, let pages = book?.pages else { return }
            for page in pages {
                guard let value = values[page.id] else { continue }
                if value == .available { unavailablePages.remove(page.id) }
                else {
                    unavailablePages.insert(page.id)
                    refreshingPages.remove(page.id)
                    entryRecoveryTokens.removeValue(forKey: page.id)
                }
            }
        }
        layoutFrames()
        remember()
        prefetch()
    }

    /// 首批快照之后文件可能已经迁移，后续 sorted 也必须沿同一批变更前进。
    private func relocatedLoadingPages(_ original: [Page]) -> [Page] {
        var pages = original
        for change in loadingFileChanges {
            switch change {
            case .removed: break
            case let .moved(from, to):
                let moving = Set(pages.filter { $0.id.hasPrefix(from) }.map(\.id))
                let existing = Set(pages.map(\.id)).subtracting(moving)
                pages = pages.compactMap { page in
                    guard moving.contains(page.id), let destination = Self.rebased(page.id, from: from, to: to.location) else {
                        guard page.id == to.location else { return page }
                        var result = page
                        if page.entry.identity != to.identity { result.metadata = nil }
                        result.entry = to
                        return result
                    }
                    guard !existing.contains(destination) else { return nil }
                    var result = page
                    result.entry.identity.location = destination
                    if page.id == from { result.entry = to }
                    return result
                }
            case let .rewritten(entry, _, metadata):
                for index in pages.indices where pages[index].id == entry.location {
                    pages[index].entry = entry
                    pages[index].metadata = metadata
                }
            case .added: break
            }
        }
        return pages
    }

    private func applyLoading(_ event: BookLoadEvent) {
        guard isVirtualBook else { apply(event); return }
        switch event {
        case let .sorted(pages):
            if book?.pages.isEmpty == true, !loadingFileChanges.isEmpty {
                // 首批页前到达的变更尚未作用于任何页；快照到达后重放，先占位再生成取图计划。
                // 读库可能已看到迁移后的位置，删除前缀也要跟随同批后续的移动。
                var removed: [Location] = []
                for change in loadingFileChanges {
                    switch change {
                    case let .removed(location): removed.append(location)
                    case let .moved(from, to): removed = removed.map { Self.rebased($0, from: from, to: to.location) ?? $0 }
                    case .added, .rewritten: break
                    }
                }
                unavailablePages.formUnion(pages.filter { page in removed.contains { page.id.hasPrefix($0) } }.map(\.id))
                book?.pages = pages
                applyVirtualFileChanges(loadingFileChanges, recordLoadingChanges: false)
                apply(.sorted(book?.pages ?? []))
            } else { apply(.sorted(relocatedLoadingPages(pages))) }
        case let .metadata(values):
            // 实时变更已刷新身份，在途的旧位置结果不能盖过它。
            let values = values.filter { location, _ in
                !loadingFileChanges.contains { change in
                    switch change {
                    case let .removed(removed): location.hasPrefix(removed)
                    case let .moved(from, to): location.hasPrefix(from) || location.hasPrefix(to.location)
                    case let .rewritten(entry, _, _): location == entry.location
                    case .added: false
                    }
                }
            }
            apply(.metadata(values))
        case let .availability(values):
            apply(.availability(values.filter { location, _ in
                !loadingFileChanges.contains { change in
                    switch change {
                    case let .removed(removed): location.hasPrefix(removed)
                    case let .moved(from, to): location.hasPrefix(from) || location.hasPrefix(to.location)
                    case .added, .rewritten: false
                    }
                }
            }))
        case .appended, .playlistRevision: apply(event)
        }
    }

    private func layoutFrames() {
        let allPages = book?.pages ?? []
        let paged = settings.browseMode == .paged
        let pages = paged ? allPages : Array(allPages.prefix { $0.metadata != nil })
        let layout = PageLayout(pageMode: paged ? settings.pageMode : .single, direction: settings.direction, firstPageSingle: paged && settings.firstPageSingle, widePage: paged ? settings.widePage : .asIs)
        frames = PageFrameEngine.frames(aspectRatios: pages.map { page in
            page.metadata.map { Double($0.pixelSize.width) / Double($0.pixelSize.height) }
        }, layout: layout)
        guard !allPages.isEmpty else { currentFrame = 0; return }
        let found = anchor.flatMap { location in allPages.firstIndex { $0.id == location } }
        let index = found ?? min(max(anchorIndex, 0), allPages.count - 1)
        currentFrame = frameIndex(containing: index, part: anchorPart) ?? frameIndex(containing: index) ?? min(currentFrame, max(0, frames.count - 1))
        if found != nil || book?.isEnumerated == true {
            anchorIndex = index
            anchor = allPages[index].id
        }
    }

    private func frameIndex(containing page: Int, part: PagePart? = nil) -> Int? {
        frames.firstIndex { frame in frame.elements.contains { $0.page == page && (part == nil || $0.part == part) } }
    }

    private func readingFirst(in frame: PageFrame) -> PageFrameElement? {
        settings.direction == .leftToRight ? frame.elements.first : frame.elements.last
    }

    private func remember() {
        guard let book, !book.pages.isEmpty else { return }
        let snapshot = BookMemory(book: book.location, settings: bookLayer, lastPage: anchor, lastPageIndex: anchorIndex, openedAt: openedAt)
        memory = snapshot
        saveTask?.cancel()
        let current = generation
        saveTask = Task { [weak self, store] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            await store.saveBookMemory(snapshot)
            let resolved = await store.resolve(for: snapshot.book)
            guard !Task.isCancelled, let self, current == self.generation, self.memory == snapshot else { return }
            let previous = self.settings
            var next = resolved
            if self.inheritsDisplayMode {
                self.inheritsDisplayMode = false
                self.base = resolved
            } else {
                // 默认可能刚被别的窗口切换过，这里不采用；真正的设置变化由 settingsChanged 处理。
                for field in Self.displayModeFields { field.copy(self.resolved, &next) }
            }
            self.resolved = next
            self.settings = self.effectiveSettings()
            if Self.onlyDisplayAppearanceChanged(from: previous, to: self.settings) { return }
            self.layoutFrames()
            self.prefetch()
            if !self.isVirtualBook, previous.sort != self.settings.sort || previous.recursion != self.settings.recursion { self.reloadBook() }
        }
    }

    /// 保留当前页身份；该项已移除时停在原序号，越界时停在最后一页。
    public func reloadBook() {
        guard let location = book?.location else { return }
        generation += 1
        loadTask?.cancel()
        playlistRevision = nil
        pendingPlaylistRevision = nil
        loadingFileChanges.removeAll()
        refreshTask?.cancel()
        refreshingPages.removeAll()
        entryRecoveryTokens.removeAll()
        pipeline.cancelAll(session: id)
        remember()
        loadID = generation
        book = Book(location: location)
        frames = []
        currentFrame = 0
        loadError = nil
        loadTask = loading(loader.load(location, settings: settings, startingAt: anchor), generation: generation)
    }

    /// 只为尚未包含在当前快照中的列表变更重新加载。
    public func playlistChanged(revision: UInt64) {
        if let playlistRevision {
            if revision > playlistRevision { reloadBook() }
        } else if loadTask != nil {
            pendingPlaylistRevision = max(pendingPlaylistRevision ?? 0, revision)
        } else { reloadBook() }
    }

    private func loading(_ stream: AsyncThrowingStream<BookLoadEvent, any Error>, generation current: Int) -> Task<Void, Never> {
        Task { [weak self] in
            defer {
                if let self, current == self.generation {
                    self.loadTask = nil
                    self.loadingFileChanges.removeAll()
                    if self.pendingPlaylistRevision != nil {
                        self.pendingPlaylistRevision = nil
                        self.reloadBook()
                    }
                }
            }
            do {
                for try await event in stream {
                    guard !Task.isCancelled, let self, current == self.generation else { return }
                    if case let .playlistRevision(revision) = event {
                        self.playlistRevision = revision
                        if let pending = self.pendingPlaylistRevision {
                            self.pendingPlaylistRevision = nil
                            if pending > revision { self.reloadBook(); return }
                        }
                        continue
                    }
                    self.applyLoading(event)
                    if self.pendingBookOpened, let book = self.book, !book.pages.isEmpty {
                        self.pendingBookOpened = false
                        self.onBookOpened?(book.location)
                    }
                }
            } catch {
                guard let self, current == self.generation, !Task.isCancelled else { return }
                self.loadError = error
            }
        }
    }

    private func seedRandomOrder() {
        if settings.sort.key == .random && settings.sort.randomSeed == nil {
            settings.sort.randomSeed = UInt64.random(in: .min ... .max)
            bookLayer.sort = settings.sort
        }
    }

    /// 会随切换记为默认的字段。已打开的书逐字段保持现状。
    private struct DisplayModeField {
        let isChanged: (ResolvedBookSettings, ResolvedBookSettings) -> Bool
        let copy: (ResolvedBookSettings, inout ResolvedBookSettings) -> Void
        let isCleared: (BookSettings, BookSettings) -> Bool

        init<Value: Equatable>(_ resolved: WritableKeyPath<ResolvedBookSettings, Value>, _ book: KeyPath<BookSettings, Value?>) {
            isChanged = { $0[keyPath: resolved] != $1[keyPath: resolved] }
            copy = { $1[keyPath: resolved] = $0[keyPath: resolved] }
            isCleared = { $0[keyPath: book] != nil && $1[keyPath: book] == nil }
        }
    }

    private static let displayModeFields = [
        DisplayModeField(\.browseMode, \.browseMode), DisplayModeField(\.pageMode, \.pageMode),
        DisplayModeField(\.scaleMode, \.scaleMode), DisplayModeField(\.fixedScale, \.fixedScale),
    ]

    private static func onlyDisplayAppearanceChanged(from previous: ResolvedBookSettings, to current: ResolvedBookSettings) -> Bool {
        var normalized = current
        normalized.effects = previous.effects
        normalized.background = previous.background
        return normalized == previous
    }

    private func settingsChanged(keepingDisplayMode: Bool = false) async {
        let current = generation
        guard book != nil else {
            let global = await store.global()
            guard current == generation, book == nil else { return }
            self.global = global
            // 自己切换的模式还没写完时，写完后的事件会再来一次。
            guard displayModeTask == nil else { return }
            resolved = global.defaultBook
            base = resolved
            let next = effectiveSettings()
            if next != settings { settings = next }
            return
        }
        guard let location = book?.location else { return }
        let resolved = await store.resolve(for: location)
        let global = await store.global()
        guard current == generation else { return }
        let previous = settings
        let previousGlobal = self.global
        var layer = resolved
        for field in Self.displayModeFields where keepingDisplayMode || !field.isChanged(base, resolved) { field.copy(self.resolved, &layer) }
        base = resolved
        self.resolved = layer
        self.global = global
        let next = effectiveSettings()
        settings = next
        if Self.onlyDisplayAppearanceChanged(from: previous, to: next),
           previousGlobal.prefetch == global.prefetch,
           previousGlobal.maxDecodeLongSide == global.maxDecodeLongSide {
            return
        }
        seedRandomOrder()
        layoutFrames()
        remember()
        restartAdjacent()
        if !isVirtualBook, previous.sort != settings.sort || previous.recursion != settings.recursion { reloadBook() }
    }

    private func prefetch() {
        guard let pages = book?.pages, !pages.isEmpty else { pipeline.setPrefetchPlan(PrefetchPlan(), session: id); return }
        var items: [PrefetchItem] = []
        if settings.browseMode == .paged {
            if global.prefetch.currentBookPages {
                items = pages.map { PrefetchItem(identity: $0.entry.identity, renditions: [.thumbnail, .metadata], priority: .book) }
            }
            let last = min(pages.count, anchorIndex + 1 + max(0, global.prefetch.viewerReadAheadPages))
            if anchorIndex + 1 < last {
                for index in (anchorIndex + 1)..<last { items.append(PrefetchItem(identity: pages[index].entry.identity, renditions: [], priority: .near)) }
            }
            appendDisplayPrefetch(to: &items, pages: pages)
        } else {
            let visible = visiblePages ?? anchorIndex..<(anchorIndex + 1)
            let lower = min(max(visible.lowerBound, 0), pages.count)
            let upper = min(max(visible.upperBound, lower), pages.count)
            let margin = Int((Double(upper - lower) * max(0, global.prefetch.galleryMarginScreens)).rounded(.up))
            let nearby = max(0, lower - margin)..<min(pages.count, upper + margin)
            for index in pages.indices {
                if nearby.contains(index) {
                    items.append(PrefetchItem(identity: pages[index].entry.identity, renditions: [.thumbnail, .browse, .metadata], priority: index >= lower && index < upper ? .visible : .near))
                } else if global.prefetch.currentBookPages {
                    items.append(PrefetchItem(identity: pages[index].entry.identity, renditions: [.thumbnail, .metadata], priority: .book))
                }
            }
        }
        appendAdjacent(to: &items)
        items.removeAll { unavailablePages.contains($0.identity.location) || refreshingPages.contains($0.identity.location) }
        pipeline.setPrefetchPlan(PrefetchPlan(items: items), session: id)
    }

    /// 当前帧前后各 `viewerDecodeFrames` 个页帧，不含当前帧。与缩略图、原始字节分条记录。
    private func appendDisplayPrefetch(to items: inout [PrefetchItem], pages: [Page]) {
        guard let viewport else { return }
        let radius = max(0, global.prefetch.viewerDecodeFrames)
        let lower = max(frames.startIndex, currentFrame - radius)
        let upper = min(frames.endIndex, currentFrame + radius + 1)
        for index in lower..<upper where index != currentFrame {
            let fitted = PageFrameFit.fit(frame: frames[index], pages: pages, viewport: viewport, backingScale: backingScale, settings: settings)
            for (element, target) in fitted.displayTargets(settings: settings, maxDecodeLongSide: global.maxDecodeLongSide) {
                items.append(PrefetchItem(identity: pages[element.page].entry.identity, renditions: [.display(target)], priority: .near))
            }
        }
    }

    /// 同一身份、同一组渲染件只留一条。当前书计划里已有的页（例如 `.book`）不再追加 `.adjacent`。
    private func appendAdjacent(to items: inout [PrefetchItem]) {
        var seen = Set(items.map { PlanKey(identity: $0.identity, renditions: $0.renditions) })
        for item in adjacentItems {
            guard seen.insert(PlanKey(identity: item.identity, renditions: item.renditions)).inserted else { continue }
            items.append(item)
        }
    }

    private func restartAdjacent() {
        cancelAdjacent()
        prefetch()
        startAdjacent()
    }

    private func cancelAdjacent() {
        adjacentToken += 1
        adjacentTask?.cancel()
        adjacentTask = nil
        adjacentItems = []
    }

    private func startAdjacent() {
        guard !isVirtualBook, let sort = shelfSort, let current = book?.location, let parent = current.parent else { return }
        let neighborCount = max(0, global.prefetch.neighborBooks)
        let covers = global.prefetch.shelfCovers
        guard neighborCount > 0 || covers else { return }
        let token = adjacentToken
        let bookshelf = bookshelf
        let loader = loader
        let store = store
        adjacentTask = Task { [weak self] in
            let items = await Self.makeAdjacentItems(
                parent: parent, current: current, sort: sort, neighborCount: neighborCount, covers: covers,
                bookshelf: bookshelf, loader: loader, store: store
            )
            guard let self, let items, self.adjacentToken == token else { return }
            self.adjacentItems = items
            self.prefetch()
        }
    }

    /// 取消时返回 nil，调用方不要写回。目录失败返回空计划，不触碰 `loadError`。
    private static func makeAdjacentItems(
        parent: Location, current: Location, sort: SortSpec, neighborCount: Int, covers: Bool,
        bookshelf: any Bookshelf, loader: any BookLoader, store: any SettingsStore
    ) async -> [PrefetchItem]? {
        if Task.isCancelled { return nil }
        let books: [Entry]
        do {
            guard let sorted = try await firstSorted(bookshelf.items(in: parent, sort: sort)) else { return [] }
            books = sorted
        } catch {
            return abandoned(error) ? nil : []
        }
        var items: [PrefetchItem] = []
        var seen = Set<ContentIdentity>()
        var loaded: [Location: [Page]] = [:]
        func append(_ identity: ContentIdentity) {
            if seen.insert(identity).inserted {
                items.append(PrefetchItem(identity: identity, renditions: Self.adjacentRenditions, priority: .adjacent))
            }
        }
        if neighborCount > 0, let index = books.firstIndex(where: { $0.location == current }) {
            for entry in books.dropFirst(index + 1).prefix(neighborCount) {
                if Task.isCancelled { return nil }
                let settings = await store.resolve(for: entry.location)
                if Task.isCancelled { return nil }
                do {
                    guard let pages = try await lastSortedPages(loader.load(entry.location, settings: settings, startingAt: nil)) else { continue }
                    loaded[entry.location] = pages
                    for page in pages { append(page.entry.identity) }
                } catch {
                    if abandoned(error) { return nil }
                    continue
                }
            }
        }
        if covers {
            for entry in books {
                if Task.isCancelled { return nil }
                let cover: Location?
                do { cover = try await bookshelf.cover(of: entry.location, priority: .adjacent) } catch {
                    if abandoned(error) { return nil }
                    continue
                }
                guard let cover else { continue }
                let identity: ContentIdentity?
                if let page = loaded[entry.location]?.first(where: { $0.id == cover }) {
                    identity = page.entry.identity
                } else {
                    let settings = await store.resolve(for: entry.location)
                    if Task.isCancelled { return nil }
                    do {
                        identity = try await pageIdentity(loader.load(entry.location, settings: settings, startingAt: nil), location: cover)
                    } catch {
                        if abandoned(error) { return nil }
                        continue
                    }
                }
                if let identity { append(identity) }
            }
        }
        return Task.isCancelled ? nil : items
    }

    /// 只取第一次 `.sorted` 后离开循环，从而结束流。目录缓存命中时，FileBookshelf 会因此取消后面的来源刷新。
    private static func firstSorted(_ stream: AsyncThrowingStream<ShelfEvent, any Error>) async throws -> [Entry]? {
        for try await event in stream {
            if case let .sorted(entries) = event { return entries }
        }
        return nil
    }

    /// 流正常结束后采用最后一次 `.sorted`；流里没有则跳过这本书。
    private static func lastSortedPages(_ stream: AsyncThrowingStream<BookLoadEvent, any Error>) async throws -> [Page]? {
        var sorted: [Page]?
        for try await event in stream {
            if case let .sorted(pages) = event { sorted = pages }
        }
        return sorted
    }

    /// 事件里一出现该位置就取这一页并结束流。
    private static func pageIdentity(_ stream: AsyncThrowingStream<BookLoadEvent, any Error>, location: Location) async throws -> ContentIdentity? {
        for try await event in stream {
            let pages: [Page]
            switch event {
            case let .appended(value): pages = value
            case let .sorted(value): pages = value
            case .metadata, .availability, .playlistRevision: continue
            }
            if let page = pages.first(where: { $0.id == location }) { return page.entry.identity }
        }
        return nil
    }

    private static func abandoned(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError
    }

    private static let adjacentRenditions: Set<RenditionSpec> = [.thumbnail, .metadata]

    private struct PlanKey: Hashable {
        var identity: ContentIdentity
        var renditions: Set<RenditionSpec>
    }
}
