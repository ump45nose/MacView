import Foundation
import Testing
@testable import MVCommands

@Test func defaultBindingsHaveNoConflictsAndSupportMacNavigation() {
    let bindings = CoreCommands.all.flatMap(\.defaultBindings)
    #expect(BindingResolver.conflicts(in: bindings).isEmpty)
    var resolver = BindingResolver(bindings: bindings)
    let start = ContinuousClock.now
    // 焦点在书架或页面列表时也能翻页；左右键按画面方向，空格按阅读顺序。
    for scope in [InputScope.viewer, .list] {
        #expect(resolver.feed(KeyChord("Right"), scope: scope, at: start) == .command(.frameRight, nil))
        #expect(resolver.feed(KeyChord("Left"), scope: scope, at: start) == .command(.frameLeft, nil))
        #expect(resolver.feed(KeyChord("Space"), scope: scope, at: start) == .command(.frameNext, nil))
        #expect(resolver.feed(KeyChord("Space", modifiers: .shift), scope: scope, at: start) == .command(.framePrevious, nil))
    }
    #expect(resolver.feed(KeyChord("Right", modifiers: .option), scope: .viewer, at: start) == .command(.pageNext, nil))
    #expect(resolver.feed(KeyChord("o", modifiers: .command), scope: .global, at: start) == .command(.fileOpen, nil))
    #expect(resolver.feed(KeyChord("f", modifiers: [.control, .command]), scope: .viewer, at: start) == .command(.fullScreenToggle, nil))
    #expect(resolver.feed(KeyChord("g"), scope: .viewer, at: start) == .pending([KeyChord("g")]))
    #expect(resolver.feed(KeyChord("g"), scope: .viewer, at: start + .milliseconds(100)) == .command(.pageFirst, nil))
    #expect(resolver.feed(KeyChord("d"), scope: .textInput, at: start) == .unmatched)

    // 作用域区分与带参数默认绑定（预设槽、评分、效果、递归）
    for scope in [InputScope.viewer, .list] {
        #expect(resolver.feed(KeyChord("Delete", modifiers: .command), scope: scope, at: start) == .command(.fileDelete, nil))
        #expect(resolver.feed(KeyChord("r", modifiers: [.command, .option]), scope: scope, at: start) == .command(.fileReveal, nil))
        #expect(resolver.feed(KeyChord("d", modifiers: .command), scope: scope, at: start) == .command(.bookmarkAdd, nil))
        #expect(resolver.feed(KeyChord("l", modifiers: .command), scope: scope, at: start) == .command(.playlistAddCurrent, nil))
        for (key, command) in [("0", CommandID.ratingSet0), ("1", .ratingSet1), ("2", .ratingSet2), ("3", .ratingSet3), ("4", .ratingSet4), ("5", .ratingSet5)] {
            #expect(resolver.feed(KeyChord(key, modifiers: .option), scope: scope, at: start) == .command(command, nil))
        }
        for slot in 1...9 {
            #expect(resolver.feed(KeyChord(String(slot), modifiers: .control), scope: scope, at: start) == .command(.displayProfileApply, ["slot": .number(Double(slot))]))
        }
    }
    #expect(resolver.feed(KeyChord("r", modifiers: [.command, .shift]), scope: .viewer, at: start) == .command(.recursionToggle, nil))
    #expect(resolver.feed(KeyChord("r", modifiers: [.command, .shift]), scope: .list, at: start) == .unmatched)
    #expect(resolver.feed(KeyChord("e"), scope: .viewer, at: start) == .command(.effectsToggle, nil))
    #expect(resolver.feed(KeyChord("e"), scope: .list, at: start) == .unmatched)
    #expect(resolver.feed(KeyChord("e"), scope: .textInput, at: start) == .unmatched)
    #expect(resolver.feed(KeyChord("1", modifiers: .control), scope: .textInput, at: start) == .unmatched)
    for scope in [InputScope.global, .viewer, .list] {
        #expect(resolver.feed(KeyChord("e", modifiers: [.command, .option]), scope: scope, at: start) == .command(.effectsPanelToggle, nil))
    }
    #expect(resolver.feed(KeyChord("e", modifiers: [.command, .option]), scope: .textInput, at: start) == .unmatched)
}

@Test func p0CommandsHaveTitlesCategoriesAndMenuEntries() {
    let required: [String: [CommandID]] = [
        "page": [.frameNext, .framePrevious, .pageNext, .pagePrevious, .pageFirst, .pageLast, .pageJump],
        "book": [.bookNext, .bookPrevious, .fileOpen, .bookReveal],
        "view": [.browsePaged, .browseWaterfall, .browseVerticalStrip, .browseHorizontalStrip,
                 .pageModeToggle, .readingDirectionToggle, .firstPageSingleToggle,
                 .widePageAsIs, .widePageSingle, .widePageSplit],
        "zoom": [.zoomOriginal, .zoomFitWindow, .zoomFitWidth, .zoomFitHeight, .zoomFill, .zoomFixed,
                 .zoomDevicePixel, .zoomIn, .zoomOut, .zoomAllowUpscaleToggle, .magnifierToggle, .keepZoomOnPageTurnToggle],
        "sort": [.sortName, .sortModified, .sortCreated, .sortSize, .sortType, .sortRandom,
                 .sortAscending, .sortDescending, .sortFoldersFirstToggle, .recursionToggle],
        "window": [.windowNew, .windowNewTab, .fullScreenToggle, .bookshelfToggle, .pageListToggle, .docksToggle],
        "other": [.retryFailed, .settingsOpen],
    ]
    let catalog = CoreCommands.all
    let ids = Set(catalog.map(\.id))
    #expect(ids.count == catalog.count)
    for (category, commands) in required {
        for command in commands {
            #expect(catalog.contains { $0.id == command && $0.category == category })
        }
    }
    let menu = menuCommands(CoreCommands.defaultMenu.roots)
    #expect(Set(menu) == ids)
    #expect(menu.count == ids.count)
    for descriptor in catalog {
        #expect(!String(localized: descriptor.title).isEmpty)
        #expect(!descriptor.category.isEmpty)
        #expect(descriptor.id.rawValue.contains("."))
        #expect(descriptor.defaultBindings.allSatisfy { $0.command == descriptor.id })
    }
    let roots = CoreCommands.defaultMenu.roots.compactMap { node -> String? in
        if case let .submenu(titleKey, _) = node { return titleKey }; return nil
    }
    #expect(roots == ["文件", "显示", "翻页", "书", "脚本", "窗口"])
    let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
    for item in CoreCommands.defaultToolbar {
        if let descriptor = byID[CommandID(item.rawValue)] {
            #expect(!(descriptor.symbol ?? "").isEmpty, "默认工具栏命令 \(descriptor.id.rawValue) 应有 symbol")
        }
    }
}

private func menuCommands(_ nodes: [MenuNode]) -> [CommandID] {
    nodes.flatMap { node -> [CommandID] in
        return switch node {
        case let .command(command): [command]
        case let .submenu(_, children): menuCommands(children)
        case .dynamic, .separator: []
        }
    }
}
