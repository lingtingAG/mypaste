import Foundation

/// 马赛克涂抹模式：像素马赛克（采样原图色块）或彩色涂鸦（纯色笔刷遮挡）。
public enum MosaicMode: String, CaseIterable, Codable, Sendable {
    case pixel
    case doodle

    public var title: String {
        switch self {
        case .pixel: return "像素马赛克"
        case .doodle: return "彩色涂鸦"
        }
    }
}

/// 三套界面样式基因（取景框 / 十字准星 / 叠层卡片），供菜单栏、设置界面、截图工具栏三组各自独立选用。
public enum InterfaceTheme: String, CaseIterable, Codable, Sendable {
    case viewfinder
    case crosshair
    case stack

    public var title: String {
        switch self {
        case .viewfinder: return "方案 A · 取景框"
        case .crosshair: return "方案 B · 十字准星"
        case .stack: return "方案 C · 叠层卡片"
        }
    }
}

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
        static let mosaicMode = prefix + "mosaicMode"
        static let mosaicLineWidth = prefix + "mosaicLineWidth"
        static let interfaceTheme = prefix + "interfaceTheme"
        static let menuBarTheme = prefix + "menuBarTheme"
        static let settingsTheme = prefix + "settingsTheme"
        static let toolbarTheme = prefix + "toolbarTheme"
        static let glassEnabled = prefix + "glassEnabled"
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
            prefix + "clickOutsideSelectionSelectsFullScreen": false,
            prefix + "historyLimit": 50,
            prefix + "historyDiskLimitMB": 500,
            Key.toolLineWidth: 4.0,
            Key.toolFontSize: 20.0,
            Key.toolColor: RGBAColor.red.hexString,
            prefix + "saveFormat": SaveFormat.png.rawValue,
            prefix + "jpegQuality": 0.92,
            prefix + "pinLimit": 20,
            prefix + "captureDelaySeconds": 0,
            prefix + "recordDelaySeconds": 0,
            prefix + "recordingResolution": RecordingResolution.native.rawValue,
            prefix + "recordIncludeMenuBar": false,
            Key.mosaicMode: MosaicMode.doodle.rawValue,
            Key.mosaicLineWidth: 8.0,
            Key.glassEnabled: false,
        ])
        // 旧版只有一个 interfaceTheme：首次拆分后把旧选择迁移到三组独立键，保证升级后三处外观不变。
        let legacyTheme = defaults.string(forKey: Key.interfaceTheme)
            .flatMap(InterfaceTheme.init(rawValue:)) ?? .viewfinder
        for key in [Key.menuBarTheme, Key.settingsTheme, Key.toolbarTheme] where defaults.object(forKey: key) == nil {
            defaults.set(legacyTheme.rawValue, forKey: key)
        }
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

    public var recordShortcut: Shortcut {
        get { shortcut(forKey: "recordShortcut") ?? .record }
        set { setShortcut(newValue, forKey: "recordShortcut") }
    }

    public var fullRecordShortcut: Shortcut {
        get { shortcut(forKey: "fullRecordShortcut") ?? .fullRecord }
        set { setShortcut(newValue, forKey: "fullRecordShortcut") }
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

    /// 已有选区时单击选区外是否改成全屏。默认关闭：单击选区外不改动选区，拖拽仍然可以重选。
    public var clickOutsideSelectionSelectsFullScreen: Bool {
        get { defaults.bool(forKey: prefix + "clickOutsideSelectionSelectsFullScreen") }
        set { set(newValue, key: "clickOutsideSelectionSelectsFullScreen") }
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

    /// 马赛克默认涂抹模式：默认彩色涂鸦（拿起就是铅笔式笔刷），设置页可改，工具栏切换时同步写回。
    public var mosaicMode: MosaicMode {
        get {
            guard let raw = defaults.string(forKey: Key.mosaicMode),
                  let mode = MosaicMode(rawValue: raw) else { return .doodle }
            return mode
        }
        set { set(newValue.rawValue, fullKey: Key.mosaicMode) }
    }

    /// 马赛克笔刷线宽档位（对应笔刷直径见 `Annotation.mosaicBrushWidth`）。
    public var mosaicLineWidth: CGFloat {
        get {
            let value = defaults.double(forKey: Key.mosaicLineWidth)
            return value > 0 ? CGFloat(value) : 8
        }
        set { set(Double(newValue > 0 ? newValue : 8), fullKey: Key.mosaicLineWidth) }
    }

    /// 菜单栏图标与下拉菜单样式；写入后立即广播设置变更。
    public var menuBarTheme: InterfaceTheme {
        get { theme(forKey: Key.menuBarTheme) }
        set { set(newValue.rawValue, fullKey: Key.menuBarTheme) }
    }

    /// 设置窗口自身的视觉皮肤。
    public var settingsTheme: InterfaceTheme {
        get { theme(forKey: Key.settingsTheme) }
        set { set(newValue.rawValue, fullKey: Key.settingsTheme) }
    }

    /// 截图工具栏样式。
    public var toolbarTheme: InterfaceTheme {
        get { theme(forKey: Key.toolbarTheme) }
        set { set(newValue.rawValue, fullKey: Key.toolbarTheme) }
    }

    private func theme(forKey key: String) -> InterfaceTheme {
        guard let raw = defaults.string(forKey: key),
              let theme = InterfaceTheme(rawValue: raw) else { return .viewfinder }
        return theme
    }

    /// 浮层材质开关：默认关闭；写入后广播 `.myPasteSettingsDidChange`。
    public var glassEnabled: Bool {
        get { defaults.bool(forKey: Key.glassEnabled) }
        set { set(newValue, fullKey: Key.glassEnabled) }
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

    /// 开始录屏前的倒计时：仅允许 0 / 3 / 5 / 10 秒。
    public static let recordDelays = [0, 3, 5, 10]

    public var recordDelaySeconds: Int {
        get {
            let value = defaults.integer(forKey: prefix + "recordDelaySeconds")
            return Self.recordDelays.contains(value) ? value : 0
        }
        set { set(Self.recordDelays.contains(newValue) ? newValue : 0, key: "recordDelaySeconds") }
    }

    /// 录屏分辨率档位；未知取值回落到原始分辨率。
    public var recordingResolution: RecordingResolution {
        get {
            guard let raw = defaults.string(forKey: prefix + "recordingResolution"),
                  let resolution = RecordingResolution(rawValue: raw) else { return .native }
            return resolution
        }
        set { set(newValue.rawValue, key: "recordingResolution") }
    }

    /// 录屏画面是否包含系统菜单栏：默认 false，排除菜单栏后菜单栏上的红点计时也不会进成片。
    public var recordIncludeMenuBar: Bool {
        get { defaults.bool(forKey: prefix + "recordIncludeMenuBar") }
        set { set(newValue, key: "recordIncludeMenuBar") }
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

    /// 录屏默认保存目录：系统影片目录下的 `MyPaste`（`~/Movies/MyPaste`），与截图保存目录分开。
    public static var defaultRecordSaveDirectory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("MyPaste", isDirectory: true)
    }

    /// 录屏保存目录：默认取 `defaultRecordSaveDirectory`，不跟随截图的 `saveDirectory`。
    public var recordSaveDirectory: URL {
        get {
            if let raw = defaults.string(forKey: prefix + "recordSaveDirectory"), !raw.isEmpty {
                return URL(fileURLWithPath: raw, isDirectory: true)
            }
            return Self.defaultRecordSaveDirectory
        }
        set {
            set(newValue.path, key: "recordSaveDirectory")
        }
    }

    /// 恢复录屏默认保存目录，只清除录屏自己的覆盖值，不动截图保存目录。
    public func resetRecordSaveDirectory() {
        defaults.removeObject(forKey: prefix + "recordSaveDirectory")
        NotificationCenter.default.post(name: .myPasteSettingsDidChange, object: self)
    }

    /// 设置窗口上次停留的分页（`PreferencesPage.rawValue`）；没写过就是 0，非法取值由设置窗口回落到第一页。
    public var preferencesPage: Int {
        get { defaults.integer(forKey: prefix + "preferencesPage") }
        set { set(newValue, key: "preferencesPage") }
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
