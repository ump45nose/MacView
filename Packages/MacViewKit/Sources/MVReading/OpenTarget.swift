import MVFoundation

/// 外部文件归一化后的书和可选页面。
public struct OpenTarget: Equatable, Sendable {
    public let book: Location
    public let page: Location?

    public init(book: Location, page: Location?) {
        self.book = book
        self.page = page
    }

    public static func normalize(_ entries: [(Location, EntryKind)]) -> [OpenTarget] {
        var seen = Set<Location>()
        return entries.compactMap { location, kind in
            let target: OpenTarget
            switch kind {
            case .image, .video:
                guard let parent = location.parent else { return nil }
                target = OpenTarget(book: parent, page: location)
            case .directory, .archive:
                target = OpenTarget(book: location, page: nil)
            case .other:
                return nil
            }
            return seen.insert(target.book).inserted ? target : nil
        }
    }
}
