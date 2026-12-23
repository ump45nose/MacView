import Foundation

/// 图片超出视口时，滚动到顶部或底部之后何时翻页。
///
/// 滚到头不会立刻翻：鼠标滚轮要停一下再滚，或到头后继续滚几格；触控板要重新起手，再推一小段，一次手势最多翻一页，惯性不翻。
/// 翻页之后剩下的滚动丢弃，不会带着新的一页往下走。
public struct EdgeTurn: Sendable {
    public enum Phase: Sendable {
        /// 没有相位的滚轮。
        case wheel
        case began, changed, ended
        /// 触控板松手后的惯性。
        case momentum
    }

    public enum Action: Sendable, Equatable {
        case pan, turn, ignore
    }

    /// 两次滚轮隔这么久算停了一下。
    public static let wheelPause = 0.25
    /// 到头后不停顿时，继续滚这么多格也翻。
    public static let wheelNotches = 6
    /// 翻页后丢弃剩下的滚轮，最多这么久。
    public static let wheelSettle = 0.6
    /// 触控板到头后要再推的点数。
    public static let trackpadTravel = 40.0

    private var lastWheel = -Double.infinity
    private var turnedAt: Double?
    private var notches = 0
    private var goesDown: Bool?

    private var startedAtEdge: Bool?
    private var travel = 0.0
    private var turnedInGesture = false

    public init() {}

    /// `deltaY` 小于 0 是往下看；`atEdge` 是这个方向在滚动之前已经到头。`time` 用秒。
    public mutating func feed(deltaY: Double, atEdge: Bool, phase: Phase, time: Double) -> Action {
        phase == .wheel ? wheel(deltaY: deltaY, atEdge: atEdge, time: time) : trackpad(deltaY: deltaY, atEdge: atEdge, phase: phase)
    }

    private mutating func wheel(deltaY: Double, atEdge: Bool, time: Double) -> Action {
        let paused = time - lastWheel >= Self.wheelPause
        lastWheel = time
        if let turnedAt {
            if !paused, time - turnedAt < Self.wheelSettle { return .ignore }
            self.turnedAt = nil
        }
        guard deltaY != 0 else { return .pan }
        if goesDown != (deltaY < 0) { notches = 0 }
        goesDown = deltaY < 0
        guard atEdge else {
            notches = 0
            return .pan
        }
        notches += 1
        guard paused || notches >= Self.wheelNotches else { return .pan }
        notches = 0
        turnedAt = time
        return .turn
    }

    private mutating func trackpad(deltaY: Double, atEdge: Bool, phase: Phase) -> Action {
        if phase == .began {
            startedAtEdge = nil
            travel = 0
            turnedInGesture = false
        }
        if turnedInGesture { return .ignore }
        guard phase != .momentum, deltaY != 0 else { return .pan }
        // 起手的第一段位移决定这次手势是不是从头上开始。
        if startedAtEdge == nil { startedAtEdge = atEdge }
        guard atEdge, startedAtEdge == true else {
            startedAtEdge = false
            return .pan
        }
        if travel != 0, (travel < 0) != (deltaY < 0) { travel = 0 }
        travel += deltaY
        guard abs(travel) >= Self.trackpadTravel else { return .pan }
        turnedInGesture = true
        return .turn
    }
}
