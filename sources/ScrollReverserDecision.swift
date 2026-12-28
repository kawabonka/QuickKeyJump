import Foundation

/// 六个滚轮方向字段（对应 `CGEventField` 的三组 axis1/axis2）。
/// 纯值类型：反转逻辑可独立单测，读写 CGEvent 的副作用留在 `ScrollReverserManager`。
struct ScrollWheelDeltas: Equatable {
    var axis1: Int64
    var axis2: Int64
    var pointAxis1: Int64
    var pointAxis2: Int64
    var fixedAxis1: Double
    var fixedAxis2: Double
}

/// 全局反转鼠标滚轮方向的纯决策（默认关闭）。
/// 参考 tungsten-edge 的 ScrollReverserDecision 实现。
enum ScrollReverserDecision {
    /// 只反转离散滚轮（`scrollWheelEventIsContinuous == 0` = 带格子的外接鼠标滚轮）。
    /// 触控板、妙控鼠标、开了平滑滚动的鼠标发的是连续事件，一律放行——
    /// 它们的方向归系统「自然滚动」管，跟着反会把触控板一起翻过来。
    /// 动量滚动只出现在连续事件上，已被这一条覆盖。
    static func shouldReverse(isContinuous: Bool) -> Bool {
        !isContinuous
    }

    static func reversed(_ deltas: ScrollWheelDeltas) -> ScrollWheelDeltas {
        ScrollWheelDeltas(
            axis1: negated(deltas.axis1),
            axis2: negated(deltas.axis2),
            pointAxis1: negated(deltas.pointAxis1),
            pointAxis2: negated(deltas.pointAxis2),
            fixedAxis1: -deltas.fixedAxis1,
            fixedAxis2: -deltas.fixedAxis2
        )
    }

    /// `Int64.min` 取负会溢出崩溃。真实滚轮 delta 是个位数，这里做绝对防御，
    /// 确保全局 CGEventTap 不会因为异常事件崩溃。
    private static func negated(_ value: Int64) -> Int64 {
        value == .min ? .max : -value
    }
}

/// CGEventTap 熔断重启策略：60 秒内最多自动重新启用 3 次，超出后保持关闭（熔断），
/// 需要用户在偏好设置中重新开关一次才会重建 tap。
struct ScrollEventTapRecoveryPolicy: Equatable {
    static let window: TimeInterval = 60
    static let maximumReenables = 3

    private(set) var disableTimes: [TimeInterval] = []
    private(set) var isFused = false

    mutating func recordDisable(at now: TimeInterval) -> Bool {
        guard !isFused else { return false }
        disableTimes.removeAll { now - $0 > Self.window }
        guard disableTimes.count < Self.maximumReenables else {
            isFused = true
            return false
        }
        disableTimes.append(now)
        return true
    }
}
