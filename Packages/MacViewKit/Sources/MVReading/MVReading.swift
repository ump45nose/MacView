// MVReading：书与页、BookLoader、Bookshelf、PageFrameEngine 与 ReaderSession。职责与契约见 docs/architecture.md §2、§4。
import MVFoundation
import MVIO
import MVMedia
import MVSettings

public struct Page: Sendable, Identifiable, Hashable {
    public var entry: Entry
    public var metadata: ImageMetadata?

    public init(entry: Entry, metadata: ImageMetadata? = nil) {
        self.entry = entry
        self.metadata = metadata
    }

    public var id: Location { entry.location }
}

public struct Book: Sendable, Hashable {
    public var location: Location
    public var pages: [Page]
    /// 枚举与排序是否已完成；完成前 `pages` 按到达顺序排列。
    public var isEnumerated: Bool

    public init(location: Location, pages: [Page] = [], isEnumerated: Bool = false) {
        self.location = location
        self.pages = pages
        self.isEnumerated = isEnumerated
    }
}

/// 首访按到达顺序 appended，枚举完成后 sorted；缓存命中先 sorted，后台发现差异再 sorted。
/// 命中的元数据立即交付，其余按阅读顺序分批 metadata；流结束表示全部完成。
public enum BookLoadEvent: Sendable {
    /// 虚拟书快照对应的资料库变更序号，先于快照页发送。
    case playlistRevision(UInt64)
    case appended([Page])
    case sorted([Page])
    case metadata([Location: ImageMetadata])
    /// 虚拟书按容器校验后的来源状态；占位元数据不代表来源可用。
    case availability([Location: Availability])
}

public protocol BookLoader: Sendable {
    func load(_ location: Location, settings: ResolvedBookSettings, startingAt page: Location?) -> AsyncThrowingStream<BookLoadEvent, any Error>
}

/// 首访 appended 后 sorted；缓存命中先 sorted，后台发现差异再 sorted。
public enum ShelfEvent: Sendable {
    case appended([Entry])
    case sorted([Entry])
}

/// `ReaderSession.openNeighborBook` 的结果。
public enum NeighborOutcome: Sendable, Equatable {
    /// 已打开；`skipped` 是途中跳过的没有图片或视频的文件夹数。
    case opened(skipped: Int)
    /// 这个方向上没有可看的书。
    case noMore
    /// 读取失败（原因在 `loadError`），或被别的打开操作取代。
    case failed
}

public enum NavigationDirection: Sendable {
    case forward, backward
}

public protocol Bookshelf: Sendable {
    /// 目录下的书：子文件夹与压缩包。
    func items(in directory: Location, sort: SortSpec) -> AsyncThrowingStream<ShelfEvent, any Error>
    func cover(of book: Location, priority: IOPriority) async throws -> Location?
    /// 在位置仍存在时记住排序所需的书信息。
    func rememberBook(_ book: Location) async
    /// 书架顺序中的相邻书；到头时为 nil。
    func neighbor(of book: Location, _ direction: NavigationDirection, sort: SortSpec) async throws -> Location?
    /// 只含一个子文件夹且没有媒体的目录，自动进入下一层。
    func passThrough(_ location: Location) async throws -> Location
}

public enum PagePart: Sendable, Hashable {
    case whole, leftHalf, rightHalf
}

public struct PageFrameElement: Sendable, Hashable {
    public var page: Int
    public var part: PagePart

    public init(page: Int, part: PagePart = .whole) {
        self.page = page
        self.part = part
    }
}

/// 分页模式下一次显示的内容；元素按画面从左到右排列，页帧序列按逻辑阅读顺序排列。
public struct PageFrame: Sendable, Hashable {
    public var elements: [PageFrameElement]

    public init(elements: [PageFrameElement]) {
        self.elements = elements
    }
}

public struct PageLayout: Sendable, Hashable {
    public var pageMode: PageMode
    public var direction: ReadingDirection
    public var firstPageSingle: Bool
    public var widePage: WidePagePolicy

    public init(pageMode: PageMode, direction: ReadingDirection, firstPageSingle: Bool, widePage: WidePagePolicy) {
        self.pageMode = pageMode
        self.direction = direction
        self.firstPageSingle = firstPageSingle
        self.widePage = widePage
    }
}

public enum PageMove: Sendable, Equatable {
    case nextFrame, previousFrame, nextPage, previousPage, first, last
    /// 跳到包含该页序号的页帧。
    case index(Int)
}

public extension Bookshelf {
    func rememberBook(_ book: Location) async {}
}
