import Foundation

public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults: UserDefaults
    private let prefix = "com.mypaste."

    /// 高频读取的键：一次构造，getter 不再每次拼字符串。
    ///
    /// 这些键每帧都会被读到（放大镜开关、工具样式），运行时拼接 `prefix` 是纯浪费。
    private enum Key {
        private static let prefix = "com.mypaste."
        static let playSound = prefix + "playSound"
        static let showMagnifier = prefix + "showMagnifier"
        static let toolColor = prefix + "toolColor"
        static let toolLineWidth = prefix + "toolLineWidth"
        static let toolFontSize = prefix + "toolFontSize"
    }

    /// `showMagnifier` 每帧读一次（`shouldDrawMagnifier`），缓存一份内存镜像。
    /// 本项目里这个键只由 `AppSettings` 自己写，读缓存与读 UserDefaults 等价。
    private var cachedShowMagnifier: Bool
    private let cacheLock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.playSound: true,
            Key.showMagnifier: true,
            prefix + "autoSave": false,
            prefix + "historyLimit": 50,
            prefix + "historyDiskLimitMB": 500,
            Key.toolLineWidth: 4.0,
            Key.toolFontSize: 20.0,
            Key.toolColor: RGBAColor.red.hexString,
            prefix + "saveFormat": SaveFormat.png.rawValue,
            prefix + "jpegQuality": 0.92,
            prefix + "pinLimit": 20,
            prefix + "captureDelaySeconds": 0,
        ])
        cachedShowMagnifier = defaults.bool(forKey: Key.showMagnifier)
    }

    public var captureShortcut: Shortcut {
        get { shortcut(forKey: "captureShortcut") ?? .capture }
        set { setShortcut(newValue, forKey: "captureShortcut") }
    }

    public var pinShortcut: Shortcut {
        get { shortcut(forKey: "pinShortcut") ?? .pin }
        set { setShortcut(newValue, forKey: "pinShortcut") }
    }

    public var fullScreenShortcut: Shortcut {
        get { shortcut(forKey: "fullScreenShortcut") ?? .fullScreen }
        set { setShortcut(newValue, forKey: "fullScreenShortcut") }
    }

    public var playSound: Bool {
        get { defaults.bool(forKey: Key.playSound) }
        set { set(newValue, fullKey: Key.playSound) }
    }

    public var showMagnifier: Bool {
        get {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return cachedShowMagnifier
        }
        set {
            cacheLock.lock()
            cachedShowMagnifier = newValue
            cacheLock.unlock()
            set(newValue, fullKey: Key.showMagnifier)
        }
    }

    public var autoSave: Bool {
        get { defaults.bool(forKey: prefix + "autoSave") }
        set { set(newValue, key: "autoSave") }
    }

    public var historyLimit: Int {
        get { max(10, defaults.integer(forKey: prefix + "historyLimit")) }
        set { set(max(10, newValue), key: "historyLimit") }
    }

    public var historyDiskLimitMB: Int {
        get { max(100, defaults.integer(forKey: prefix + "historyDiskLimitMB")) }
        set { set(max(100, newValue), key: "historyDiskLimitMB") }
    }

    public var toolLineWidth: CGFloat {
        get {
            let value = defaults.double(forKey: Key.toolLineWidth)
            return value > 0 ? CGFloat(value) : 4
        }
        set { set(Double(newValue), fullKey: Key.toolLineWidth) }
    }

    public var toolFontSize: CGFloat {
        get {
            let value = defaults.double(forKey: Key.toolFontSize)
            return value > 0 ? TextMetrics.clampedFontSize(CGFloat(value)) : 20
        }
        set { set(Double(TextMetrics.clampedFontSize(newValue)), fullKey: Key.toolFontSize) }
    }

    public var toolColor: RGBAColor {
        get {
            if let raw = defaults.string(forKey: Key.toolColor),
               let color = RGBAColor(hexString: raw) {
                return color
            }
            return .red
        }
        set { set(newValue.hexString, fullKey: Key.toolColor) }
    }

    public var saveFormat: SaveFormat {
        get {
            guard let raw = defaults.string(forKey: prefix + "saveFormat"),
                  let format = SaveFormat(rawValue: raw) else { return .png }
            return format
        }
        set { set(newValue.rawValue, key: "saveFormat") }
    }

    public var jpegQuality: CGFloat {
        get {
            let value = defaults.double(forKey: prefix + "jpegQuality")
            return value > 0 ? min(1, max(0.1, CGFloat(value))) : 0.92
        }
        set { set(Double(min(1, max(0.1, newValue))), key: "jpegQuality") }
    }

    /// 记住上次选择的标注工具。文字工具与移动工具不作为跨会话初始工具：
    /// 前者会让新会话一点击就弹输入框，后者等价于没有偏好。
    public var lastTool: Tool {
        get {
            guard let raw = defaults.string(forKey: prefix + "lastTool"),
                  let tool = Tool(rawValue: raw),
                  Self.rememberedTools.contains(tool) else { return .move }
            return tool
        }
        set { set(newValue.rawValue, key: "lastTool") }
    }

    private static let rememberedTools: [Tool] = [
        .rectangle, .ellipse, .arrow, .pen, .marker, .mosaic, .blur, .number, .eraser
    ]

    /// 截图前倒计时：仅允许 0 / 3 / 5 秒。
    public var captureDelaySeconds: Int {
        get {
            let value = defaults.integer(forKey: prefix + "captureDelaySeconds")
            return [0, 3, 5].contains(value) ? value : 0
        }
        set {
            set([0, 3, 5].contains(newValue) ? newValue : 0, key: "captureDelaySeconds")
        }
    }

    /// 同时保留的贴图数量上限。到达上限时由用户选择替换哪一张，或取消本次贴图。
    public var pinLimit: Int {
        get { max(5, min(100, defaults.integer(forKey: prefix + "pinLimit"))) }
        set { set(max(5, min(100, newValue)), key: "pinLimit") }
    }

    public var saveDirectory: URL {
        get {
            if let raw = defaults.string(forKey: prefix + "saveDirectory"), !raw.isEmpty {
                return URL(fileURLWithPath: raw, isDirectory: true)
            }
            return Self.defaultSaveDirectory
        }
        set {
            set(newValue.path, key: "saveDirectory")
        }
    }

    public static var defaultSaveDirectory: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return pictures.appendingPathComponent("MyPaste", isDirectory: true)
    }

    public var hasCompletedWelcome: Bool {
        get { defaults.bool(forKey: prefix + "hasCompletedWelcome") }
        set { set(newValue, key: "hasCompletedWelcome") }
    }

    /// 是否提交过文字标注：没用过之前，选区建立时给一次文字输入引导、工具栏文字按钮带提示描边
    public var hasUsedTextAnnotation: Bool {
        get { defaults.bool(forKey: prefix + "hasUsedTextAnnotation") }
        set { set(newValue, key: "hasUsedTextAnnotation") }
    }

    private func shortcut(forKey key: String) -> Shortcut? {
        guard let data = defaults.data(forKey: prefix + key) else { return nil }
        return try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    private func setShortcut(_ shortcut: Shortcut, forKey key: String) {
        guard let data = try? JSONEncoder().encode(shortcut) else { return }
        defaults.set(data, forKey: prefix + key)
        NotificationCenter.default.post(name: .myPasteSettingsDidChange, object: self)
    }

    private func set<T>(_ value: T, key: String) {
        defaults.set(value, forKey: prefix + key)
        NotificationCenter.default.post(name: .myPasteSettingsDidChange, object: self)
    }

    /// 键名已经是完整键：高频读取的键走这里，省掉运行时拼接
    private func set<T>(_ value: T, fullKey: String) {
        defaults.set(value, forKey: fullKey)
        NotificationCenter.default.post(name: .myPasteSettingsDidChange, object: self)
    }
}
