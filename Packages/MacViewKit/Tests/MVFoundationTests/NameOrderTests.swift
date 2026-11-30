import Foundation
import Testing
@testable import MVFoundation

struct NameOrderTests {
    @Test("自然数字、中文拼音、全角数字及中英文混排保持全序")
    func numericAndPinyin() {
        #expect(NameOrder.compare("2.jpg", "10.jpg") == .orderedAscending)
        #expect(NameOrder.compare("阿2.jpg", "波1.jpg") == .orderedAscending)
        #expect(NameOrder.compare("２.jpg", "１２.jpg") == .orderedAscending)
        let names = ["阿10.jpg", "2.jpg", "波1.jpg", "阿2.jpg", "A1.jpg", "a２.jpg", "Ａ12.jpg", "10.jpg", "あ.jpg", "_1.jpg"]
        let ordered = names.sorted { NameOrder.compare($0, $1) == .orderedAscending }
        for a in ordered.indices {
            #expect(NameOrder.compare(ordered[a], ordered[a]) == .orderedSame)
            for b in ordered.indices where a < b {
                #expect(NameOrder.compare(ordered[a], ordered[b]) == .orderedAscending)
                #expect(NameOrder.compare(ordered[b], ordered[a]) == .orderedDescending)
                for c in ordered.indices where b < c { #expect(NameOrder.compare(ordered[a], ordered[c]) == .orderedAscending) }
            }
        }
    }

    @Test("Finder 按名称排序快照对照（中文拼音部分除外）")
    func finderOrder() {
        // 期望顺序由 macOS Finder 的 `sort (every file of folder ...) by name` 实测采集。
        let input = [
            "10.jpg", "2.jpg", "1.jpg", "02.jpg", "002.jpg",
            "a10.jpg", "a2.jpg", "A3.jpg", "b.jpg", "20.jpg", "100.jpg",
            "x_10.jpg", "x_2.jpg", "x-2.jpg", "x 2.jpg",
            "é2.jpg", "e10.jpg", "１２.jpg", "3.png",
        ]
        let expectedFromFinder = [
            "1.jpg", "2.jpg", "02.jpg", "002.jpg", "3.png",
            "10.jpg", "１２.jpg", "20.jpg", "100.jpg",
            "a2.jpg", "A3.jpg", "a10.jpg", "b.jpg",
            "é2.jpg", "e10.jpg",
            "x 2.jpg", "x_2.jpg", "x_10.jpg", "x-2.jpg",
        ]
        #expect(input.sorted { NameOrder.compare($0, $1) == .orderedAscending } == expectedFromFinder)
    }
}
