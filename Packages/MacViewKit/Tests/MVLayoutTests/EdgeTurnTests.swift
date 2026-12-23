import MVLayout
import Testing

struct EdgeTurnTests {
    @Test("滚轮滚到头不马上翻，停一下再滚才翻")
    func wheelPause() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 0) == .pan)
        #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: 0.05) == .pan)
        #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: 0.5) == .turn)
    }

    @Test("滚轮到头后不停顿，继续滚够格数也翻；剩下的滚动丢弃")
    func wheelKeepsGoing() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 0) == .pan)
        var time = 0.0
        for _ in 1..<EdgeTurn.wheelNotches {
            time += 0.05
            #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: time) == .pan)
        }
        #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: time + 0.05) == .turn)
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: time + 0.1) == .ignore)
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: time + 0.4) == .pan)
    }

    @Test("一直不停地滚，翻页后也不会一直丢弃")
    func wheelSettles() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: 1) == .turn)
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 1.2) == .ignore)
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 1.4) == .ignore)
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 1.62) == .pan)
    }

    @Test("滚轮换方向后重新计数")
    func wheelReverses() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -1, atEdge: false, phase: .wheel, time: 0) == .pan)
        for step in 1...4 { #expect(edge.feed(deltaY: -1, atEdge: true, phase: .wheel, time: Double(step) * 0.05) == .pan) }
        for step in 5...9 { #expect(edge.feed(deltaY: 1, atEdge: true, phase: .wheel, time: Double(step) * 0.05) == .pan) }
    }

    @Test("触控板在途中滚到头不翻，惯性也不翻")
    func trackpadArrives() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -30, atEdge: false, phase: .began, time: 0) == .pan)
        #expect(edge.feed(deltaY: -100, atEdge: true, phase: .changed, time: 0.01) == .pan)
        #expect(edge.feed(deltaY: -100, atEdge: true, phase: .momentum, time: 0.02) == .pan)
    }

    @Test("触控板在头上重新起手，推够距离翻一页，同一次手势不再动")
    func trackpadTurns() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: 0, atEdge: false, phase: .began, time: 0) == .pan)
        #expect(edge.feed(deltaY: -25, atEdge: true, phase: .changed, time: 0.01) == .pan)
        #expect(edge.feed(deltaY: -25, atEdge: true, phase: .changed, time: 0.02) == .turn)
        #expect(edge.feed(deltaY: -80, atEdge: false, phase: .changed, time: 0.03) == .ignore)
        #expect(edge.feed(deltaY: -80, atEdge: false, phase: .momentum, time: 0.04) == .ignore)
        #expect(edge.feed(deltaY: -10, atEdge: false, phase: .began, time: 1) == .pan)
    }

    @Test("触控板来回推时，反方向的距离不相抵")
    func trackpadReverses() {
        var edge = EdgeTurn()
        #expect(edge.feed(deltaY: -30, atEdge: true, phase: .began, time: 0) == .pan)
        #expect(edge.feed(deltaY: 30, atEdge: true, phase: .changed, time: 0.01) == .pan)
        #expect(edge.feed(deltaY: 15, atEdge: true, phase: .changed, time: 0.02) == .turn)
    }
}
