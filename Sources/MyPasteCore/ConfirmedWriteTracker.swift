import Foundation

/// 跟踪用户已经确认、但仍在后台进行的写盘（贴图原图、另存为）。
/// 正常退出时等待这些写入完成；超时则由调用方决定是否取消退出。
public final class ConfirmedWriteTracker: @unchecked Sendable {
    public static let shared = ConfirmedWriteTracker()

    private let lock = NSLock()
    private var pending = 0
    private var failures: UInt64 = 0

    public init() {}

    public var hasPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending > 0
    }

    public func begin() {
        lock.lock()
        pending += 1
        lock.unlock()
    }

    /// 退出前记录此值，区分等待期间失败的写入和此前已经提示过的错误。
    public var failureCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }

    public func end(failed: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        precondition(pending > 0)
        pending -= 1
        if failed { failures &+= 1 }
    }

    /// 等到没有在途写入，或超时。不阻塞调用线程；超时返回 `false`。
    public func waitUntilIdle(timeout: TimeInterval) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(max(0, timeout))
        while hasPending {
            if Task.isCancelled || ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }
}
