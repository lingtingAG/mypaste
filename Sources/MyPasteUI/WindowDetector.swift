import AppKit
import CoreGraphics

public struct DetectedWindow {
    public let windowID: CGWindowID
    public let ownerName: String
    public let windowName: String?
    public let localRect: CGRect
    public let cocoaRect: CGRect

    public var title: String {
        let name = windowName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty || name == ownerName {
            return ownerName
        }
        return "\(ownerName) — \(name)"
    }
}

public final class WindowDetector: @unchecked Sendable {
    /// 窗口列表是全局的：多屏会话共享一份快照，避免每块屏幕各查一次
    static let shared = WindowDetector()

    private struct CachedWindow: Sendable {
        let windowID: CGWindowID
        let ownerPID: pid_t
        let ownerName: String
        let windowName: String?
        let cgBounds: CGRect
    }

    private let lock = NSLock()
    private var cachedWindows: [CachedWindow] = []
    private var hasLoaded = false
    private var cacheDate = Date.distantPast
    private let cacheInterval: TimeInterval = 0.12
    private var isRefreshing = false
    private static let refreshQueue = DispatchQueue(label: "com.mypaste.windowdetector", qos: .userInitiated)

    public init() {}

    public func window(at localPoint: CGPoint, on screen: NSScreen, excludingPID: pid_t = getpid()) -> DetectedWindow? {
        let windows = windowList()
        guard let primaryHeight = NSScreen.screens.first?.frame.maxY else { return nil }

        let cocoaPoint = CGPoint(
            x: screen.frame.minX + localPoint.x,
            y: screen.frame.maxY - localPoint.y
        )

        for info in windows {
            guard info.ownerPID != excludingPID else { continue }
            let cocoaRect = CGRect(
                x: info.cgBounds.minX,
                y: primaryHeight - info.cgBounds.maxY,
                width: info.cgBounds.width,
                height: info.cgBounds.height
            )
            guard cocoaRect.contains(cocoaPoint) else { continue }
            let clipped = cocoaRect.intersection(screen.frame)
            guard !clipped.isNull, clipped.width >= 12, clipped.height >= 12 else { continue }

            let localRect = CGRect(
                x: clipped.minX - screen.frame.minX,
                y: screen.frame.maxY - clipped.maxY,
                width: clipped.width,
                height: clipped.height
            )
            return DetectedWindow(
                windowID: info.windowID,
                ownerName: info.ownerName,
                windowName: info.windowName,
                localRect: localRect,
                cocoaRect: cocoaRect
            )
        }
        return nil
    }

    private func windowList() -> [CachedWindow] {
        let now = Date()
        lock.lock()
        if hasLoaded {
            let snapshot = cachedWindows
            let shouldRefresh = now.timeIntervalSince(cacheDate) >= cacheInterval
            lock.unlock()
            if shouldRefresh { requestRefresh() }
            return snapshot
        }
        lock.unlock()
        // 首次查询同步做：否则会话刚开始的窗口高亮要等后台结果才出现
        let fresh = Self.copyWindowList()
        lock.lock()
        cachedWindows = fresh
        cacheDate = now
        hasLoaded = true
        lock.unlock()
        return fresh
    }

    /// 过期后在后台刷新，主线程先用旧快照。
    /// CGWindowListCopyWindowInfo 是跨进程查询，窗口多时几毫秒起，
    /// 放在主线程会周期性卡住十字线跟随鼠标。
    private func requestRefresh() {
        lock.lock()
        guard !isRefreshing else {
            lock.unlock()
            return
        }
        isRefreshing = true
        lock.unlock()
        Self.refreshQueue.async { [weak self] in
            let snapshot = Self.copyWindowList()
            guard let self else { return }
            self.lock.lock()
            self.cachedWindows = snapshot
            self.cacheDate = Date()
            self.hasLoaded = true
            self.isRefreshing = false
            self.lock.unlock()
        }
    }

    private static let ignoredOwners: Set<String> = ["Window Server", "Dock", "Control Center"]

    private static func copyWindowList() -> [CachedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        var parsed: [CachedWindow] = []
        parsed.reserveCapacity(rawList.count)
        for info in rawList {
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0 else { continue }
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            guard let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha > 0.03 else { continue }
            guard let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { continue }
            guard cgBounds.width >= 24, cgBounds.height >= 24 else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            guard !owner.isEmpty, !ignoredOwners.contains(owner) else { continue }
            let windowName = info[kCGWindowName as String] as? String
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
            parsed.append(CachedWindow(
                windowID: windowID,
                ownerPID: ownerPID,
                ownerName: owner,
                windowName: windowName,
                cgBounds: cgBounds
            ))
        }
        return parsed
    }
}
