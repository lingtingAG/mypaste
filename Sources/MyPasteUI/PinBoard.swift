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
    /// 延迟删除期间强持有贴图：贴图先析构会让删除永远不执行，文件残留到下次启动清扫。
    private var pendingDeletions: [URL: PinWindowController] = [:]
    /// 恢复时发现文件已缺失的记录数：这些记录被判为不可恢复并从清单丢弃。
    private(set) var missingFileCount = 0
    /// 测试用：最近一次「贴图文件缺失」提示的正文（文案必须与清单是否写回一致）
    private(set) var lastMissingFileNoticeDetail: String?
    /// 测试用：几何变化后的落盘延迟。
    var persistDebounce: TimeInterval = 0.25
    /// 测试用：adopt 写出前的延迟。
    static var testingAdoptDelay: TimeInterval = 0
    /// 到达上限时询问替换哪张。返回要关闭的贴图；`nil` 表示取消本次贴图。
    /// 测试可注入选择结果；未注入时弹出选择框。
    var onPinLimitReached: (([PinWindowController]) -> PinWindowController?)?
    /// 测试用：清单实际写盘次数（内容未变的重复保存不计入）。
    private(set) var persistWriteCount = 0
    private var lastPersistedRecords: [PersistedPin]?
    /// 最近一次已请求写入的目标（含在途异步写）；最近一次请求写入失败时置 nil 强制下次重试。
    private var lastRequestedRecords: [PersistedPin]?
    private var persistSequence: UInt64 = 0
    private var lastPersistedSequence: UInt64 = 0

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
        pngData: Data? = nil,
        waitsForHostPNG: Bool = false
    ) -> PinWindowController? {
        if pins.count >= AppSettings.shared.pinLimit {
            guard let victim = choosePinToReplace(), pins.contains(where: { $0 === victim }) else { return nil }
            victim.closePin()
        }
        let frame = placedFrame(
            preferredSize: preferredSize,
            rect: rect,
            restore: nil,
            screen: screen,
            scale: scale,
            imageSize: CGSize(width: image.width, height: image.height)
        )
        let plan = makeFilePlan(
            originalFileURL: originalFileURL,
            pngData: pngData,
            image: image,
            waitsForHostPNG: waitsForHostPNG
        )
        let controller = PinWindowController(
            image: image,
            frame: frame,
            originalText: originalText,
            originalFileURL: plan.existingFileURL,
            plannedFileURL: plan.url,
            persistenceID: UUID(),
            initialDisplaySize: frame.size
        )
        configure(controller, restore: nil, plan: plan)
        return controller
    }

    /// 回填已编码的 PNG：贴图窗口已经先出现（不等整图编码），
    /// 这里补上文件内容。贴图若在此之前已关闭，文件不会留在贴图目录里。
    public func attachEncodedPNG(_ pin: PinWindowController, pngData: Data) {
        guard var plan = pendingPlans[pin.persistenceID] else { return }
        pendingPlans[pin.persistenceID] = nil
        plan.pngData = pngData
        plan.image = nil
        writePlannedFile(for: pin, plan: plan)
    }

    /// 贴图原图还没落盘就失败了：撤掉文件计划并更新清单。
    /// 贴图退化为仅本次运行有效，不再被当作「有文件未保存」。
    func abandonPendingFile(for pin: PinWindowController) {
        guard let plan = pendingPlans.removeValue(forKey: pin.persistenceID) else { return }
        abandonPlannedFile(for: pin, url: plan.url)
    }

    private func abandonPlannedFile(for pin: PinWindowController, url: URL) {
        pin.discardPlannedFile(url)
        persistNow()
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
            let missing = restore(records)
            store.sweepOrphans(
                referencedFileNames: referencedNames(also: records),
                protectedURLs: protectedURLs
            )
            if missing > 0 {
                // 文件已缺失的记录不再写回清单
                let rewritten = persistNow()
                showMissingFileNotice(missing, manifestRewritten: rewritten)
            }
        case let .partial(records):
            AppNotice.show(
                title: "部分贴图记录无法读取",
                detail: "已恢复可读取的贴图，原始清单未覆盖。",
                duration: 4,
                dedupe: false
            )
            let missing = restore(records)
            // 不扫孤儿、不写回，避免丢掉未能解码的记录所引用的文件
            if missing > 0 {
                showMissingFileNotice(missing, manifestRewritten: false)
            }
        }
    }

    var hasUnsavedPins: Bool {
        pins.contains { $0.plannedFileURL != nil && $0.ownedFileURL == nil }
    }

    @discardableResult
    public func persist() -> Bool {
        persistNow(verifyManifest: true)
    }

    func schedulePersist() {
        guard !isPersistingSuppressed else { return }
        persistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistSoon()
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
        persistSoon()
    }

    public func hideAll() {
        for pin in pins {
            pin.orderOut()
        }
        persistSoon()
    }

    public func closeAll() {
        let wasSuppressed = isPersistingSuppressed
        isPersistingSuppressed = true
        for pin in Array(pins) {
            pin.closePin()
        }
        isPersistingSuppressed = wasSuppressed
        persistSoon()
    }

    /// 恢复贴图，返回「原图文件已缺失」的记录数
    private func restore(_ records: [PersistedPin]) -> Int {
        isPersistingSuppressed = true
        defer { isPersistingSuppressed = false }
        unrestoredRecords.removeAll()
        missingFileCount = 0
        for record in records {
            let url = store.rootURL.appendingPathComponent(record.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                // 文件确实不在了：判为不可恢复，丢弃并提示，不再写回清单
                missingFileCount += 1
                continue
            }
            guard let pixelSize = PinImageBacking.imagePixelSize(at: url) else {
                // 文件在但暂时读不出来：保留记录，等下次启动再试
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
                initialDisplaySize: Self.baselineSize(for: record, frame: frame),
                prepareDisplay: !record.isHidden
            )
            configure(controller, restore: record, plan: nil)
        }
        return missingFileCount
    }

    /// 贴图原图缺失的提示：文案必须与清单是否真的写回一致。
    /// 清单损坏（.partial）时按设计不写回，记录仍在原清单里，下次启动还会再提示一次。
    private func showMissingFileNotice(_ count: Int, manifestRewritten: Bool) {
        let detail = manifestRewritten
            ? "对应文件已不在贴图目录中，记录已从清单移除。"
            : "对应文件已不在贴图目录中，清单保持原样、未写回，下次启动仍会提示。"
        lastMissingFileNoticeDetail = detail
        AppNotice.show(
            title: "\(count) 张贴图文件已缺失",
            detail: detail,
            duration: 4,
            dedupe: false
        )
    }

    private func configure(
        _ controller: PinWindowController,
        restore: PersistedPin?,
        plan: FilePlan?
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
        pins.append(controller)
        if restore?.isHidden == true {
            controller.orderOut()
        } else {
            controller.show()
        }
        if let plan, plan.existingFileURL == nil {
            if plan.waitsForHostPNG {
                // 等宿主回填编码结果：贴图已经出现，文件内容稍后写入
                pendingPlans[controller.persistenceID] = plan
            } else {
                writePlannedFile(for: controller, plan: plan)
            }
        }
        // 清单先写：贴图文件内容随后落盘，中途退出也不会丢记录。
        // 建贴图一次一次发生，保持同步写；高频的几何回写才走 persistSoon。
        persistNow()
    }

    /// 超限时选出要替换的贴图。取消则返回 nil，调用方不得新建贴图、不得改清单。
    private func choosePinToReplace() -> PinWindowController? {
        if let onPinLimitReached {
            return onPinLimitReached(pins)
        }
        // 模态循环期间列表可能变化，选项必须绑定弹窗打开时的贴图。
        let candidates = pins
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "贴图数量已达上限"
        alert.informativeText = "替换将删除所选贴图及其原图，无法撤销。隐藏的贴图也计入上限。"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for (index, pin) in candidates.enumerated() {
            let hidden = pin.window?.isVisible != true
            let size = "\(pin.originalPixelCount > 0 ? "\(pin.contentView.backing.originalPixelWidth) × \(pin.contentView.backing.originalPixelHeight)" : "")"
            let title = hidden
                ? "贴图 \(index + 1)（隐藏） \(size)"
                : "贴图 \(index + 1) \(size)"
            popup.addItem(withTitle: title)
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "取消")
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = popup.indexOfSelectedItem
        guard candidates.indices.contains(index) else { return nil }
        return candidates[index]
    }

    /// 贴图文件的落盘计划：名字先定，内容随后写
    private struct FilePlan {
        var fileName: String
        var url: URL
        /// 已经在贴图目录里的文件：直接引用，不必再复制一份
        var existingFileURL: URL?
        /// 调用方已编码好的 PNG（截图路径与历史库复用同一份字节）
        var pngData: Data?
        var image: CGImage?
        var sourceURL: URL?
        /// 由宿主稍后回填编码结果：贴图先出现，不等整图编码
        var waitsForHostPNG: Bool
    }

    /// 等宿主回填 PNG 的贴图：文件内容由 attachEncodedPNG 写入
    private var pendingPlans: [UUID: FilePlan] = [:]

    private func makeFilePlan(
        originalFileURL: URL?,
        pngData: Data?,
        image: CGImage,
        waitsForHostPNG: Bool
    ) -> FilePlan {
        if let originalFileURL, isStoreFile(originalFileURL) {
            return FilePlan(
                fileName: originalFileURL.lastPathComponent,
                url: originalFileURL,
                existingFileURL: originalFileURL,
                pngData: nil,
                image: image,
                sourceURL: nil,
                waitsForHostPNG: false
            )
        }
        let fileName = PinStore.makeFileName()
        return FilePlan(
            fileName: fileName,
            url: store.rootURL.appendingPathComponent(fileName),
            existingFileURL: nil,
            pngData: pngData,
            image: image,
            sourceURL: originalFileURL,
            waitsForHostPNG: waitsForHostPNG
        )
    }

    private func writePlannedFile(for pin: PinWindowController, plan: FilePlan) {
        let store = self.store
        let pinID = pin.persistenceID
        let adoptDelay = Self.testingAdoptDelay
        ConfirmedWriteTracker.shared.begin()
        DispatchQueue.global(qos: .utility).async { [weak pin, weak self] in
            if adoptDelay > 0 {
                Thread.sleep(forTimeInterval: adoptDelay)
            }
            do {
                let url = try store.writePinFile(
                    named: plan.fileName,
                    pngData: plan.pngData,
                    image: plan.image,
                    sourceURL: plan.sourceURL
                )
                DispatchQueue.main.async {
                    defer { ConfirmedWriteTracker.shared.end() }
                    guard let self else {
                        _ = store.deleteFile(at: url)
                        return
                    }
                    if let pin, self.pins.contains(where: { $0.persistenceID == pinID && $0 === pin }) {
                        pin.attachOriginalFile(url)
                        self.persistSoon()
                    } else {
                        // 贴图已经关掉：文件不能留在贴图目录里
                        _ = store.deleteFile(at: url)
                    }
                }
            } catch {
                NSLog("MyPaste pin adopt failed: %@", error.localizedDescription)
                DispatchQueue.main.async {
                    ConfirmedWriteTracker.shared.end(failed: true)
                    if let self, let pin, self.pins.contains(where: { $0.persistenceID == pinID && $0 === pin }) {
                        self.abandonPlannedFile(for: pin, url: plan.url)
                    }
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
        pendingPlans.removeValue(forKey: pin.persistenceID)
        guard let url = pin.plannedFileURL ?? pin.ownedFileURL, store.isManagedFile(url) else {
            persistNow()
            return
        }
        let outcome = pin.scheduleOwnedFileDeletion { [store] file in
            store.deleteFile(at: file)
        }
        switch outcome {
        case .deleted, .none:
            persistSoon()
        case .deferred:
            protectedURLs.insert(url)
            // 在途复制 / 保存还没结束：强持有贴图，否则它先析构后删除永远不执行
            pendingDeletions[url] = pin
            let leftover = persistedRecord(for: pin, fileURL: url, hidden: true)
            pin.onOwnedFileDeleted = { [weak self, weak pin] file, succeeded in
                pin?.onOwnedFileDeleted = nil
                guard let self else { return }
                self.pendingDeletions.removeValue(forKey: file)
                self.protectedURLs.remove(file)
                if !succeeded {
                    self.rememberUndeleted(leftover)
                }
                self.persistSoon()
            }
            persistSoon()
        case .failed:
            rememberUndeleted(persistedRecord(for: pin, fileURL: url, hidden: true))
            persistSoon()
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
            alpha: pin.persistedAlpha,
            alwaysOnTop: pin.isAlwaysOnTop,
            originalText: pin.originalText,
            initialDisplaySize: pin.initialDisplaySize,
            isHidden: hidden
        )
    }

    /// 当前应落盘的清单内容：贴图记录 + 未删净 / 未恢复的遗留记录。
    private func currentPersistRecords() -> [PersistedPin] {
        var records: [PersistedPin] = pins.compactMap { pin in
            guard let window = pin.window, let fileURL = pin.plannedFileURL ?? pin.ownedFileURL else { return nil }
            return persistedRecord(for: pin, fileURL: fileURL, hidden: !window.isVisible)
        }
        var seenIDs = Set(records.map(\.id))
        for leftover in undeletedRecords + unrestoredRecords where seenIDs.insert(leftover.id).inserted {
            records.append(leftover)
        }
        return records
    }

    /// 高频回写的后台落盘：主线程只组清单和去重，磁盘校验、编码与写入都在 store 的串行队列里，
    /// 不再卡住拖动 / 缩放停止后的主线程。需要确定结果的路径（退出、恢复提示）仍走 persistNow。
    func persistSoon() {
        guard !isPersistingSuppressed else { return }
        persistWork?.cancel()
        persistWork = nil
        let records = currentPersistRecords()
        // 去重对齐最近一次已请求写入的目标，不能拿尚未完成回调的旧落盘记录跳过重写。
        if records == lastRequestedRecords { return }
        persistSequence &+= 1
        let sequence = persistSequence
        lastRequestedRecords = records
        store.saveRecordsAsync(records) { [weak self] error in
            guard let self else { return }
            if let error {
                NSLog("MyPaste pin manifest save failed: %@", error.localizedDescription)
                self.notifyPersistFailure()
                if sequence == self.persistSequence {
                    self.lastRequestedRecords = nil
                }
            } else {
                // 只让更新的落盘推进已完成记录，过期回调不得回滚去重基准。
                if sequence > self.lastPersistedSequence {
                    self.lastPersistedSequence = sequence
                    self.lastPersistedRecords = records
                }
                self.persistWriteCount += 1
            }
        }
    }

    /// 写回清单。返回是否真的写成功：文案要据此说明记录是否已从清单移除。
    @discardableResult
    private func persistNow(verifyManifest: Bool = false) -> Bool {
        persistWork?.cancel()
        persistWork = nil
        guard !isPersistingSuppressed else { return false }
        let records = currentPersistRecords()
        if records == lastPersistedRecords, records == lastRequestedRecords {
            // 高频回填可直接去重；显式保存（尤其退出）必须确认磁盘清单与当前记录一致。
            guard verifyManifest else { return true }
            switch store.loadManifest() {
            case .success(let saved):
                // loadManifest 会回填 fileURL，而 currentPersistRecords 不含它；只比对落盘字段。
                let persisted = saved.map { record -> PersistedPin in
                    var copy = record
                    copy.fileURL = nil
                    return copy
                }
                if persisted == records { return true }
            case .missing:
                break
            case .corrupted, .partial:
                notifyPersistFailure()
                return false
            }
        }
        persistSequence &+= 1
        let sequence = persistSequence
        do {
            // saveRecords 内部在同一串行队列中重新校验清单完整性，无需先单独读盘一次
            try store.saveRecords(records)
            lastPersistedSequence = sequence
            lastPersistedRecords = records
            lastRequestedRecords = records
            persistWriteCount += 1
            return true
        } catch {
            if sequence == persistSequence {
                lastRequestedRecords = nil
            }
            notifyPersistFailure()
            return false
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
        var names = Set(pins.compactMap { ($0.plannedFileURL ?? $0.ownedFileURL)?.lastPathComponent })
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
