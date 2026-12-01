import Foundation
import CoreGraphics

/// 贴图独立持有的原图与几何记录，与可清理的历史库分开存放。
public struct PersistedPin: Equatable, Sendable {
    public var id: UUID
    public var fileName: String
    public var frame: CGRect
    public var alpha: CGFloat
    public var alwaysOnTop: Bool
    public var originalText: String?
    public var initialDisplaySize: CGSize
    public var isHidden: Bool

    public init(
        id: UUID = UUID(),
        fileName: String,
        frame: CGRect,
        alpha: CGFloat = 1,
        alwaysOnTop: Bool = true,
        originalText: String? = nil,
        initialDisplaySize: CGSize,
        isHidden: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.frame = frame
        self.alpha = alpha
        self.alwaysOnTop = alwaysOnTop
        self.originalText = originalText
        self.initialDisplaySize = initialDisplaySize
        self.isHidden = isHidden
    }

    public var fileURL: URL?
}

/// 清单读取结果：区分“尚无文件”和“损坏”，损坏时禁止覆盖写入。
public enum PinManifestLoad: Equatable, Sendable {
    case missing
    case success([PersistedPin])
    case partial([PersistedPin])
    case corrupted
}

public final class PinStore: @unchecked Sendable {
    public static let shared = PinStore()
    public static let currentSchemaVersion = 1

    public let rootURL: URL
    public let manifestURL: URL
    private let queue = DispatchQueue(label: "com.mypaste.pins", qos: .utility)
    /// 损坏的清单禁止 saveRecords，以免把空列表写回覆盖原文件。
    private var allowManifestOverwrite = true
    /// 测试用：模拟删除失败且文件仍在。
    public var testingDeleteShouldFail = false

    public init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.rootURL = support.appendingPathComponent("MyPaste/Pins", isDirectory: true)
        }
        self.manifestURL = self.rootURL.appendingPathComponent("pins.json")
        try? SecureFileWriter.ensurePrivateDirectory(at: self.rootURL)
    }

    public var canOverwriteManifest: Bool {
        queue.sync {
            _ = loadManifestOnQueue()
            return allowManifestOverwrite
        }
    }

    /// 从历史文件 clone/硬链接，或把内存图写成贴图目录里的独立 PNG。
    /// 能 clone/硬链接时不预读整份源文件。
    public func adopt(image: CGImage, sourceURL: URL? = nil) throws -> URL {
        let id = UUID()
        let destination = rootURL.appendingPathComponent("\(id.uuidString).png")
        try SecureFileWriter.ensurePrivateDirectory(at: rootURL)
        if let sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) {
            if SpaceSavingWriter.cloneOrLink(from: sourceURL, to: destination) {
                return destination
            }
            let data = (try? Data(contentsOf: sourceURL)) ?? ImageExporter.pngData(image) ?? Data()
            guard !data.isEmpty else { throw ImageExporter.ExportError.encodingFailed }
            try SecureFileWriter.write(data, to: destination)
            return destination
        }
        guard let png = ImageExporter.pngData(image) else {
            throw ImageExporter.ExportError.encodingFailed
        }
        try SecureFileWriter.write(png, to: destination)
        return destination
    }

    /// 只删除贴图目录内的文件。成功或文件已不存在返回 true；失败且文件仍在返回 false。
    @discardableResult
    public func deleteFile(at url: URL) -> Bool {
        guard isManagedFile(url) else { return false }
        if testingDeleteShouldFail, FileManager.default.fileExists(atPath: url.path) {
            return false
        }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) {
                return true
            }
            return false
        }
    }

    public func isManagedFile(_ url: URL) -> Bool {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    /// 兼容旧调用：损坏或缺失时返回空数组，不改变“禁止覆盖”状态之外的语义。
    public func loadRecords() -> [PersistedPin] {
        switch loadManifest() {
        case .missing, .corrupted:
            return []
        case let .success(pins), let .partial(pins):
            return pins
        }
    }

    public func loadManifest() -> PinManifestLoad {
        queue.sync { loadManifestOnQueue() }
    }

    public func saveRecords(_ pins: [PersistedPin]) throws {
        try queue.sync {
            // 每次写入都重新检查磁盘：运行中被截断或改坏的清单不得覆盖。
            _ = loadManifestOnQueue()
            guard allowManifestOverwrite else {
                throw PinStoreError.manifestCorrupted
            }
            let payload = Payload(schemaVersion: Self.currentSchemaVersion, pins: pins.map(Record.init))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try SecureFileWriter.write(data, to: manifestURL)
        }
    }

    /// 删除清单未引用且不在保护集合中的 PNG。清单损坏时不要调用，以免误删。
    @discardableResult
    public func sweepOrphans(referencedFileNames: Set<String>, protectedURLs: Set<URL> = []) -> [URL] {
        queue.sync {
            let fm = FileManager.default
            guard let urls = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }
            let protected = Set(protectedURLs.map { $0.standardizedFileURL.path })
            var removed: [URL] = []
            for url in urls {
                let name = url.lastPathComponent
                guard name.lowercased().hasSuffix(".png") else { continue }
                if name == "pins.json" { continue }
                if referencedFileNames.contains(name) { continue }
                if protected.contains(url.standardizedFileURL.path) { continue }
                if deleteFileOnQueue(url) {
                    removed.append(url)
                }
            }
            return removed
        }
    }

    public enum PinStoreError: Error, Equatable {
        case manifestCorrupted
    }

    private func loadManifestOnQueue() -> PinManifestLoad {
        let fm = FileManager.default
        if !fm.fileExists(atPath: manifestURL.path) {
            allowManifestOverwrite = true
            return .missing
        }
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            allowManifestOverwrite = false
            return .corrupted
        }
        if data.isEmpty || Self.isBlankManifest(data) {
            allowManifestOverwrite = false
            return .corrupted
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            allowManifestOverwrite = false
            return .corrupted
        }
        // 旧版曾直接写成数组的兼容：当作 v1 记录列表
        let rawPins: [Any]
        if let array = object as? [Any] {
            rawPins = array
        } else if let json = object as? [String: Any] {
            if let version = json["schemaVersion"] as? Int, version > Self.currentSchemaVersion {
                allowManifestOverwrite = false
                return .corrupted
            }
            guard let pins = json["pins"] as? [Any] else {
                allowManifestOverwrite = false
                return .corrupted
            }
            rawPins = pins
        } else {
            allowManifestOverwrite = false
            return .corrupted
        }

        let decoder = JSONDecoder()
        var pins: [PersistedPin] = []
        var failed = 0
        for item in rawPins {
            guard JSONSerialization.isValidJSONObject(item),
                  let itemData = try? JSONSerialization.data(withJSONObject: item),
                  let record = try? decoder.decode(Record.self, from: itemData)
            else {
                failed += 1
                continue
            }
            var pin = record.makePin()
            pin.fileURL = rootURL.appendingPathComponent(record.fileName)
            pins.append(pin)
        }
        if failed == 0 {
            allowManifestOverwrite = true
            return .success(pins)
        }
        // 部分记录可读：恢复可用项，但禁止直接覆盖，以免丢掉仍能抢救的原始字节。
        allowManifestOverwrite = false
        return .partial(pins)
    }

    private static func isBlankManifest(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func deleteFileOnQueue(_ url: URL) -> Bool {
        guard isManagedFile(url) else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return !FileManager.default.fileExists(atPath: url.path)
        }
    }

    private struct Payload: Codable {
        var schemaVersion: Int
        var pins: [Record]
    }

    private struct Record: Codable {
        var id: UUID
        var fileName: String
        var frame: [Double]
        var alpha: Double
        var alwaysOnTop: Bool
        var originalText: String?
        var initialDisplaySize: [Double]
        var isHidden: Bool

        init(_ pin: PersistedPin) {
            id = pin.id
            fileName = pin.fileName
            frame = [pin.frame.minX, pin.frame.minY, pin.frame.width, pin.frame.height]
            alpha = pin.alpha
            alwaysOnTop = pin.alwaysOnTop
            originalText = pin.originalText
            initialDisplaySize = [pin.initialDisplaySize.width, pin.initialDisplaySize.height]
            isHidden = pin.isHidden
        }

        func makePin() -> PersistedPin {
            let frameRect = CGRect(
                x: frame.count > 0 ? frame[0] : 0,
                y: frame.count > 1 ? frame[1] : 0,
                width: frame.count > 2 ? frame[2] : 0,
                height: frame.count > 3 ? frame[3] : 0
            )
            let size = CGSize(
                width: initialDisplaySize.count > 0 ? initialDisplaySize[0] : frameRect.width,
                height: initialDisplaySize.count > 1 ? initialDisplaySize[1] : frameRect.height
            )
            return PersistedPin(
                id: id,
                fileName: fileName,
                frame: frameRect,
                alpha: CGFloat(alpha),
                alwaysOnTop: alwaysOnTop,
                originalText: originalText,
                initialDisplaySize: size,
                isHidden: isHidden
            )
        }
    }
}
