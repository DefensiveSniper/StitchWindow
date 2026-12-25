import os

/// 跨队列传递最新一帧。慢端处理期间只允许再排队一次，后续帧直接覆盖待处理值。
public final class LatestFrame<Value: Sendable>: Sendable {
    private let pending = OSAllocatedUnfairLock<Value?>(initialState: nil)

    public init() {}

    /// 返回 true 时调用方负责安排一次读取。
    public func offer(_ value: Value) -> Bool {
        pending.withLock { frame in
            let schedule = frame == nil
            frame = value
            return schedule
        }
    }

    public func take() -> Value? {
        pending.withLock { frame in
            defer { frame = nil }
            return frame
        }
    }
}
