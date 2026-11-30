import Foundation
import Testing
@testable import MVCommands

@Test("C1.3 MenuFile 编解码往返（含 dynamic 节点与 ToolbarItemID）")
func menuFileRoundTrips() throws {
    let file = MenuFile(
        mainMenu: [
            .submenu(titleKey: "文件", children: [
                .command(.fileOpen),
                .dynamic(.openWith),
                .separator,
                .dynamic(.moveTo),
                .dynamic(.copyTo),
            ]),
            .submenu(titleKey: "窗口", children: [
                .command(.layoutSchemeSave),
                .dynamic(.layoutSchemes),
            ]),
        ],
        viewerContextMenu: [
            .command(.playlistAddCurrent),
            .dynamic(.rating),
            .separator,
            .command(.fileDelete),
        ],
        toolbar: [
            .dockLeft,
            ToolbarItemID(command: .bookPrevious),
            .space,
            .bookTitle,
            .flexibleSpace,
            ToolbarItemID(command: .effectsToggle),
            .dockRight,
        ]
    )
    let encoded = try JSONEncoder().encode(file)
    let decoded = try JSONDecoder().decode(MenuFile.self, from: encoded)
    #expect(decoded == file)
    #expect(decoded.resolvedMainMenu == file.mainMenu)
    #expect(decoded.resolvedViewerContextMenu == file.viewerContextMenu)
    #expect(decoded.resolvedToolbar == file.toolbar)
}

@Test("C1.3 MenuFile 缺省字段（nil）取默认主菜单、默认右键菜单和默认工具栏")
func menuFileNilFieldsResolveToDefaults() throws {
    let empty = try JSONDecoder().decode(MenuFile.self, from: Data("{}".utf8))
    #expect(empty == MenuFile())
    #expect(empty.mainMenu == nil)
    #expect(empty.viewerContextMenu == nil)
    #expect(empty.toolbar == nil)
    #expect(empty.resolvedMainMenu == CoreCommands.defaultMenu.roots)
    #expect(empty.resolvedViewerContextMenu == CoreCommands.defaultViewerContextMenu)
    #expect(empty.resolvedToolbar == CoreCommands.defaultToolbar)
}

@Test("C1.3 旧的 MenuNode JSON（不含 dynamic）照常解码，DynamicMenuID 全部可往返")
func legacyMenuNodeJSONDecodesAndDynamicMenuIDsRoundTrip() throws {
    let legacyJSON = #"{"roots":[{"submenu":{"titleKey":"menu.view","children":[{"command":{"_0":"view.waterfall"}},{"separator":{}}]}}]}"#
    let decoded = try JSONDecoder().decode(MenuModel.self, from: Data(legacyJSON.utf8))
    #expect(decoded == MenuModel(roots: [
        .submenu(titleKey: "menu.view", children: [.command(.browseWaterfall), .separator]),
    ]))

    let allDynamic = DynamicMenuID.allCases.map { MenuNode.dynamic($0) }
    #expect(DynamicMenuID.allCases.count == 9)
    #expect(try JSONDecoder().decode([MenuNode].self, from: JSONEncoder().encode(allDynamic)) == allDynamic)

    // C1.24：默认文件菜单包含「打开来源」动态项，旧 menus.json 解码不受影响。
    let fileMenu = try #require(CoreCommands.defaultMenu.roots.first {
        if case .submenu("文件", _) = $0 { true } else { false }
    })
    if case let .submenu(_, children) = fileMenu {
        #expect(Array(children.prefix(2)) == [.command(.fileOpen), .dynamic(.sources)])
    }
    let oldMenusJSON = #"{"mainMenu":[{"submenu":{"titleKey":"文件","children":[{"command":{"_0":"file.open"}}]}}]}"#
    let decodedOld = try JSONDecoder().decode(MenuFile.self, from: Data(oldMenusJSON.utf8))
    #expect(decodedOld.mainMenu?.count == 1)
}
