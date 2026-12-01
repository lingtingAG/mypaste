import AppKit
import MyPasteCore

@MainActor
public final class PinBoard {
    private var pins: [PinWindowController] = []
    private let store: PinStore
    private var isPersistingSuppressed = false
    private var persistWork: DispatchWorkItem?
    private var undeletedRecords: [PersistedPin] = []
    /// 清单里有记录但本次未能打开的贴图，清扫和回写时仍需保留。
    private var unrestoredRecords: [PersistedPin] = []
    private var protectedURLs: Set<URL> = []
    /// 测试用：几何变化后的落盘延迟。
    var persistDebounce: TimeInterval = 0.25
    /// 测试用：adopt 写出前的延迟。
    static var testingAdoptDelay: TimeInterval = 0

    public init(store: PinStore = .shared) {
        self.store = store
    }

    public var count: Int { pins.count }

    public var visibleCount: Int {
        pins.filter { $0.window?.isVisible == true }.count
    }

    public var hasHiddenPins: Bool {
        visibleCount < pins.count
    }

    var controllers: [PinWindowController] { pins }

    @discardableResult
    public func present(
        image: CGImage,
        at rect: CGRect?,
        screen: NSScreen,
        scale: CGFloat,
        originalText: String? = nil,
        preferredSize: CGSize? = nil,
        originalFileURL: URL? = nil,
        restore: PersistedPin? = nil
    ) -> PinWindowController {
        let frame = placedFrame(
            preferredSize: preferredSize,
            rect: rect,
            restore: restore,
            screen: screen,
            scale: scale,
            imageSize: CGSize(width: image.width, height: image.height)
        )
        let ownedURL: URL?
        if let restore {
            ownedURL = store.rootURL.appendingPathComponent(restore.fileName)
        } else if let originalFileURL, isStoreFile(originalFileURL) {
            ownedURL = originalFileURL
        } else {
            ownedURL = nil
        }
        let baseline = Self.baselineSize(for: restore, frame: frame)
        let controller = PinWindowController(
            image: image,
            frame: frame,
            originalText: originalText ?? restore?.originalText,
            originalFileURL: (ownedURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }),
            persistenceID: restore?.id ?? UUID(),
            initialDisplaySize: baseline
        )
        configure(controller, restore: restore, adoptImage: restore == nil ? image : nil, adoptSource: originalFileURL)
        return controller
    }

    public func restoreAll() {
        let load = store.loadManifest()
        switch load {
        case .missing:
            return
        case .corrupted:
            AppNotice.show(
                title: "贴图记录损坏",
                detail: "未改写原文件，以免丢失仍可恢复的贴图。",
                duration: 4,
                dedupe: false
            )
            return
        case let .success(records):
            restore(records)
            store.sweepOrphans(
                referencedFileNames: referencedNames(also: records),
                protectedURLs: protectedURLs
            )
        case let .partial(records):
            AppNotice.show(
                title: "部分贴图记录无法读取",
                detail: "已恢复可读取的贴图，原始清单未覆盖。",
                duration: 4,
                dedupe: false
            )
            restore(records)
            // 不扫孤儿、不写回，避免丢掉未能解码的记录所引用的文件
        }
    }

    public func persist() {
        persistNow()
    }

    func schedulePersist() {
        guard !isPersistingSuppressed else { return }
        persistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistNow()
        }
        persistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + persistDebounce, execute: work)
    }

    func flushPersistForTests() {
        persistWork?.cancel()
        persistWork = nil
        persistNow()
    }

    public func showAll() {
        for pin in pins {
            pin.showWindowIfHidden()
        }
        persistNow()
    }

    public func hideAll() {
        for pin in pins {
            pin.orderOut()
        }
        persistNow()
    }

    public func closeAll() {
        for pin in Array(pins) {
            pin.closePin()
        }
        persistNow()
    }

    private func restore(_ records: [PersistedPin]) {
        isPersistingSuppressed = true
        defer { isPersistingSuppressed = false }
        unrestoredRecords.removeAll()
        for record in records {
            let url = store.rootURL.appendingPathComponent(record.fileName)
            guard FileManager.default.fileExists(atPath: url.path),
                  let pixelSize = PinImageBacking.imagePixelSize(at: url)
            else {
                unrestoredRecords.append(record)
                continue
            }
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(record.frame) })
                ?? NSScreen.screens.first(where: { $0.visibleFrame.contains(mouse) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            guard let screen else {
                unrestoredRecords.append(record)
                continue
            }
            let frame = placedFrame(
                preferredSize: record.frame.size,
                rect: record.frame,
                restore: record,
                screen: screen,
                scale: max(1, screen.backingScaleFactor),
                imageSize: pixelSize
            )
            let controller = PinWindowController(
                fileURL: url,
                pixelSize: pixelSize,
                frame: frame,
                originalText: record.originalText,
                persistenceID: record.id,
                initialDisplaySize: Self.baselineSize(for: record, frame: frame)
            )
            configure(controller, restore: record, adoptImage: nil, adoptSource: nil)
        }
    }

    private func configure(
        _ controller: PinWindowController,
        restore: PersistedPin?,
        adoptImage: CGImage?,
        adoptSource: URL?
    ) {
        if let restore {
            controller.window?.alphaValue = restore.alpha
            controller.setAlwaysOnTop(restore.alwaysOnTop)
        }
        controller.onCloseRequested = { [weak self] pin in
            self?.remove(pin)
        }
        controller.onGeometryChanged = { [weak self] _ in
            self?.schedulePersist()
        }
        evictIfNeeded()
        pins.append(controller)
        if restore?.isHidden == true {
            controller.orderOut()
        } else {
            controller.show()
        }
        if let adoptImage {
            adoptOriginal(for: controller, image: adoptImage, sourceURL: adoptSource)
        }
    }

    private func evictIfNeeded() {
        let limit = AppSettings.shared.pinLimit
        if pins.count >= limit, let oldest = pins.first {
            oldest.closePin()
            AppNotice.show(
                title: "贴图数量已达上限",
                detail: "已自动关闭最早的一张贴图（上限 \(limit) 张）。",
                duration: 2.5,
                dedupe: false
            )
        }
    }

    private func adoptOriginal(for pin: PinWindowController, image: CGImage, sourceURL: URL?) {
        let store = self.store
        let pinID = pin.persistenceID
        DispatchQueue.global(qos: .utility).async { [weak pin, weak self] in
            if Self.testingAdoptDelay > 0 {
                Thread.sleep(forTimeInterval: Self.testingAdoptDelay)
            }
            do {
                let url = try store.adopt(image: image, sourceURL: sourceURL)
                DispatchQueue.main.async {
                    guard let self else {
                        _ = store.deleteFile(at: url)
                        return
                    }
                    if let pin, self.pins.contains(where: { $0.persistenceID == pinID && $0 === pin }) {
                        pin.attachOriginalFile(url)
                        self.persistNow()
                    } else {
                        _ = store.deleteFile(at: url)
                    }
                }
            } catch {
                NSLog("MyPaste pin adopt failed: %@", error.localizedDescription)
                DispatchQueue.main.async {
                    AppNotice.show(
                        title: "贴图文件保存失败",
                        detail: "当前窗口仍可使用，但退出后可能无法恢复。",
                        duration: 4,
                        dedupe: false
                    )
                }
            }
        }
    }

    private func isStoreFile(_ url: URL) -> Bool {
        store.isManagedFile(url) && FileManager.default.fileExists(atPath: url.path)
    }

    private func remove(_ pin: PinWindowController) {
        pins.removeAll { $0 === pin }
        undeletedRecords.removeAll { $0.id == pin.persistenceID }
        guard let url = pin.ownedFileURL, store.isManagedFile(url) else {
            persistNow()
            return
        }
        let outcome = pin.scheduleOwnedFileDeletion { [store] file in
            store.deleteFile(at: file)
        }
        switch outcome {
        case .deleted, .none:
            persistNow()
        case .deferred:
            protectedURLs.insert(url)
            let leftover = persistedRecord(for: pin, fileURL: url, hidden: true)
            pin.onOwnedFileDeleted = { [weak self, weak pin] file, succeeded in
                pin?.onOwnedFileDeleted = nil
                guard let self else { return }
                self.protectedURLs.remove(file)
                if !succeeded {
                    self.rememberUndeleted(leftover)
                }
                self.persistNow()
            }
            persistNow()
        case .failed:
            rememberUndeleted(persistedRecord(for: pin, fileURL: url, hidden: true))
            persistNow()
        }
    }

    private func rememberUndeleted(_ record: PersistedPin) {
        if !undeletedRecords.contains(where: { $0.id == record.id }) {
            undeletedRecords.append(record)
        }
    }

    private func persistedRecord(for pin: PinWindowController, fileURL: URL, hidden: Bool) -> PersistedPin {
        let frame = pin.window?.frame ?? CGRect(origin: .zero, size: pin.initialDisplaySize)
        return PersistedPin(
            id: pin.persistenceID,
            fileName: fileURL.lastPathComponent,
            frame: frame,
            alpha: pin.window?.alphaValue ?? 1,
            alwaysOnTop: pin.isAlwaysOnTop,
            originalText: pin.originalText,
            initialDisplaySize: pin.initialDisplaySize,
            isHidden: hidden
        )
    }

    private func persistNow() {
        persistWork?.cancel()
        persistWork = nil
        guard !isPersistingSuppressed else { return }
        guard store.canOverwriteManifest else {
            notifyPersistFailure()
            return
        }
        var records: [PersistedPin] = pins.compactMap { pin in
            guard let window = pin.window, let fileURL = pin.ownedFileURL else { return nil }
            return persistedRecord(for: pin, fileURL: fileURL, hidden: !window.isVisible)
        }
        for leftover in undeletedRecords + unrestoredRecords where !records.contains(where: { $0.id == leftover.id }) {
            records.append(leftover)
        }
        do {
            try store.saveRecords(records)
        } catch {
            notifyPersistFailure()
        }
    }

    private func notifyPersistFailure() {
        AppNotice.show(
            title: "贴图记录保存失败",
            detail: "当前贴图仍可使用，但退出后可能无法恢复。",
            duration: 4,
            dedupe: true
        )
    }

    private func referencedNames(also records: [PersistedPin] = []) -> Set<String> {
        var names = Set(pins.compactMap { $0.ownedFileURL?.lastPathComponent })
        names.formUnion(undeletedRecords.map(\.fileName))
        names.formUnion(unrestoredRecords.map(\.fileName))
        names.formUnion(records.map(\.fileName))
        return names
    }

    private static func baselineSize(for restore: PersistedPin?, frame: CGRect) -> CGSize {
        if let restore {
            let size = restore.initialDisplaySize
            if size.width >= 1, size.height >= 1 {
                return size
            }
        }
        return frame.size
    }

    private func placedFrame(
        preferredSize: CGSize?,
        rect: CGRect?,
        restore: PersistedPin?,
        screen: NSScreen,
        scale: CGFloat,
        imageSize: CGSize
    ) -> CGRect {
        var size: CGSize
        if let restore {
            size = restore.frame.size
        } else if let preferredSize {
            size = preferredSize
        } else if let rect {
            size = rect.size
        } else {
            let effectiveScale = max(1, scale)
            size = CGSize(
                width: imageSize.width / effectiveScale,
                height: imageSize.height / effectiveScale
            )
        }
        size.width = max(28, size.width)
        size.height = max(28, size.height)

        let visibleFrame = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        if size.width > visibleFrame.width || size.height > visibleFrame.height {
            let factor = min(visibleFrame.width / size.width, visibleFrame.height / size.height)
            size.width = max(28, size.width * factor)
            size.height = max(28, size.height * factor)
        }

        var origin: CGPoint
        if let restore {
            origin = restore.frame.origin
        } else if let rect {
            origin = rect.origin
        } else {
            let mouse = NSEvent.mouseLocation
            let cascade = CGFloat(pins.count % 6) * 18
            origin = CGPoint(
                x: mouse.x + 16 + cascade,
                y: mouse.y - size.height - 16 - cascade
            )
        }
        if origin.x + size.width > visibleFrame.maxX {
            origin.x = visibleFrame.maxX - size.width
        }
        if origin.x < visibleFrame.minX {
            origin.x = visibleFrame.minX
        }
        if origin.y + size.height > visibleFrame.maxY {
            origin.y = visibleFrame.maxY - size.height
        }
        if origin.y < visibleFrame.minY {
            origin.y = visibleFrame.minY
        }
        return CGRect(origin: origin, size: size)
    }
}
