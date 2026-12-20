import AppKit
import CoreGraphics
import MyPasteCore

/// 渲染期高频缓存：字体、文本测量、颜色文案。
///
/// 背景：拖选 / 放大镜这类路径每帧重绘，同一份字体与排版结果被反复计算
/// （实测 2× 字体创建 + 2 次文本测量 ≈ 0.047 ms/次，拖选时每帧要算 3 次）。
/// 缓存只保存「纯函数」的结果，不改变任何像素输出。
///
/// 线程安全：主线程绘制与后台合成线程可能同时访问，状态统一由锁保护。
enum RenderFontCache {
    /// 等宽数字字体（`NSFont.monospacedDigitSystemFont`，与 `UITheme.monospacedFont` 同口径）
    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        RenderFontCacheStore.shared.font(size: size, weight: weight)
    }

    /// 等宽系统字体（`NSFont.monospacedSystemFont`）。
    ///
    /// 放大镜信息条用的是这个变体：**不能**换成 `font(size:weight:)`（等宽数字字体），
    /// 两者字宽不同（同一段文字实测 74.4pt vs 78.2pt），换过去会改变像素输出。
    static func monospacedSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        RenderFontCacheStore.shared.monospacedSystemFont(size: size, weight: weight)
    }

    /// 普通系统字体（窗口标题胶囊等使用）
    static func systemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        RenderFontCacheStore.shared.systemFont(size: size, weight: weight)
    }

    /// 文本测量：结果只与「文本 + 字体」有关，与前景色无关。
    ///
    /// 等价于 `(text as NSString).size(withAttributes: [.font: font])`。
    static func measure(_ text: String, font: NSFont) -> CGSize {
        RenderFontCacheStore.shared.measure(text, font: font)
    }
}

/// 颜色展示文案缓存。放大镜扫过照片时颜色帧帧不同，只记住最近一次。
enum RenderColorTextCache {
    /// 颜色的十六进制 / RGB 描述，命中缓存时不重新格式化
    static func displayText(for color: RGBAColor) -> RGBAColorDisplayText {
        RenderColorTextCacheStore.shared.displayText(for: color)
    }
}

// MARK: - 缓存实现

private struct RenderFontRequest: Hashable {
    let size: CGFloat
    let weight: NSFont.Weight
}

private struct RenderMeasureRequest: Hashable {
    let text: String
    let fontID: ObjectIdentifier
}

private final class RenderFontCacheStore: @unchecked Sendable {
    static let shared = RenderFontCacheStore()

    private let lock = NSLock()
    private var digitFonts: [RenderFontRequest: NSFont] = [:]
    private var monoFonts: [RenderFontRequest: NSFont] = [:]
    private var regularFonts: [RenderFontRequest: NSFont] = [:]
    private var measurements: [RenderMeasureRequest: CGSize] = [:]

    /// 测量缓存上限：拖选时角标文案一直在变，超限后整表清空（比逐条淘汰便宜）
    private static let measurementLimit = 1024

    func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let request = RenderFontRequest(size: size, weight: weight)
        lock.lock()
        defer { lock.unlock() }
        if let cached = digitFonts[request] { return cached }
        let created = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        digitFonts[request] = created
        return created
    }

    func monospacedSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let request = RenderFontRequest(size: size, weight: weight)
        lock.lock()
        defer { lock.unlock() }
        if let cached = monoFonts[request] { return cached }
        let created = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        monoFonts[request] = created
        return created
    }

    func systemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let request = RenderFontRequest(size: size, weight: weight)
        lock.lock()
        defer { lock.unlock() }
        if let cached = regularFonts[request] { return cached }
        let created = NSFont.systemFont(ofSize: size, weight: weight)
        regularFonts[request] = created
        return created
    }

    func measure(_ text: String, font: NSFont) -> CGSize {
        let request = RenderMeasureRequest(text: text, fontID: ObjectIdentifier(font))
        lock.lock()
        if let cached = measurements[request] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let size = (text as NSString).size(withAttributes: [.font: font])
        lock.lock()
        if measurements.count >= Self.measurementLimit {
            measurements.removeAll(keepingCapacity: true)
        }
        measurements[request] = size
        lock.unlock()
        return size
    }
}

private final class RenderColorTextCacheStore: @unchecked Sendable {
    static let shared = RenderColorTextCacheStore()

    private let lock = NSLock()
    /// 放大镜扫过照片时颜色几乎帧帧不同，多条目缓存会一直被整表清空。
    /// 只留最近一次：光标停住时命中，颜色变了就重算这一次。
    private var cachedColor: RGBAColor?
    private var cachedText: RGBAColorDisplayText?

    func displayText(for color: RGBAColor) -> RGBAColorDisplayText {
        lock.lock()
        if cachedColor == color, let cachedText {
            lock.unlock()
            return cachedText
        }
        lock.unlock()
        let text = color.displayText
        lock.lock()
        cachedColor = color
        cachedText = text
        lock.unlock()
        return text
    }
}
