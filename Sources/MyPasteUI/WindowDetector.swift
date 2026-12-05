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

    private struct Snapshot: @unchecked Sendable {
        let windows: [[String: Any]]
    }

    private var cachedWindows: [[String: Any]] = []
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
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0 else { continue }
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID != excludingPID else { continue }
            guard let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha > 0.03 else { continue }
            guard let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { continue }
            guard cgBounds.width >= 24, cgBounds.height >= 24 else { continue }

            let cocoaRect = CGRect(
                x: cgBounds.minX,
                y: primaryHeight - cgBounds.maxY,
                width: cgBounds.width,
                height: cgBounds.height
            )
            guard cocoaRect.contains(cocoaPoint) else { continue }
            let clipped = cocoaRect.intersection(screen.frame)
            guard !clipped.isNull, clipped.width >= 12, clipped.height >= 12 else { continue }

            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            if owner.isEmpty || owner == "Window Server" || owner == "Dock" || owner == "Control Center" {
                continue
            }
            let windowName = info[kCGWindowName as String] as? String
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
            let localRect = CGRect(
                x: clipped.minX - screen.frame.minX,
                y: screen.frame.maxY - clipped.maxY,
                width: clipped.width,
                height: clipped.height
            )
            return DetectedWindow(
                windowID: windowID,
                ownerName: owner,
                windowName: windowName,
                localRect: localRect,
                cocoaRect: cocoaRect
            )
        }
        return nil
    }

    private func windowList() -> [[String: Any]] {
        let now = Date()
        if !cachedWindows.isEmpty {
            if now.timeIntervalSince(cacheDate) >= cacheInterval { requestRefresh() }
            return cachedWindows
        }
        // 首次查询同步做：否则会话刚开始的窗口高亮要等后台结果才出现
        cachedWindows = Self.copyWindowList()
        cacheDate = now
        return cachedWindows
    }

    /// 过期后在后台刷新，主线程先用旧快照。
    /// CGWindowListCopyWindowInfo 是跨进程查询，窗口多时几毫秒起，
    /// 放在主线程会周期性卡住十字线跟随鼠标。
    private func requestRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Self.refreshQueue.async { [weak self] in
            let snapshot = Snapshot(windows: Self.copyWindowList())
            DispatchQueue.main.async {
                guard let self else { return }
                self.cachedWindows = snapshot.windows
                self.cacheDate = Date()
                self.isRefreshing = false
            }
        }
    }

    private static func copyWindowList() -> [[String: Any]] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        return CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    }
}
