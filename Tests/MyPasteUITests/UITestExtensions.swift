import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 测试专用的只读视图探针与交互驱动：集中放在测试 target，
/// 避免 `*ForTesting` 访问器持续堆在生产类型上。内部一律走真实视图层级、公开 AppKit 接口与生产事件路径。
extension NSView {
    func descendants<T: NSView>(of type: T.Type) -> [T] {
        var result = subviews.compactMap { $0 as? T }
        for subview in subviews {
            result.append(contentsOf: subview.descendants(of: type))
        }
        return result
    }
}

extension ToolbarButton {
    /// 走真实 `mouseEntered` / `mouseExited` 事件入口驱动悬停态，不直接改私有标志位。
    func simulateHover(_ hovering: Bool) {
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ) else {
            return XCTFail("无法构造鼠标事件")
        }
        if hovering {
            mouseEntered(with: event)
        } else {
            mouseExited(with: event)
        }
    }
}

extension EditorToolbarView {
    var undoControl: ToolbarButton? {
        descendants(of: ToolbarButton.self).first { $0.accessibilityLabel() == "撤销" }
    }

    var redoControl: ToolbarButton? {
        descendants(of: ToolbarButton.self).first { $0.accessibilityLabel() == "重做" }
    }

    var mosaicSegmentView: MosaicModeSegmentView? {
        descendants(of: MosaicModeSegmentView.self).first
    }

    /// 内容栈（直接子视图中的 NSStackView）完全落在面板内
    var contentFitsPanel: Bool {
        guard let stack = subviews.compactMap({ $0 as? NSStackView }).first else { return true }
        stack.layoutSubtreeIfNeeded()
        return stack.frame.height <= bounds.height + 0.5
    }

    /// 工具按钮 tag 为 100..<111（见 toolClicked 的 tag - 100），检查其中符号解析失败的个数
    var missingToolSymbolCount: Int {
        descendants(of: ToolbarButton.self).filter { (100..<111).contains($0.tag) && $0.image == nil }.count
    }

    var buttonTooltips: [String] {
        descendants(of: ToolbarButton.self).compactMap { $0.toolTip }
    }
}

extension StatusMenuPanelView {
    /// 行子视图按 `rebuildRows` 的构建顺序直接挂载在面板下
    var visibleRowTitles: [String] {
        subviews.compactMap { ($0 as? StatusMenuRowView)?.itemModel.title }
    }

    /// 通过行视图的真实点击回调展开子菜单（幂等），同时覆盖 onClick → activate → toggleSubmenu 链路
    func expandSubmenu(key: String) {
        guard let row = subviews.compactMap({ $0 as? StatusMenuRowView }).first(where: { $0.itemModel.submenuKey == key }) else {
            return XCTFail("找不到子菜单键对应的行：\(key)")
        }
        if !row.isExpanded {
            row.performClickRow()
        }
    }
}

extension UsageShortcutPairView {
    /// 说明文字超出本列可用宽度的点数（≤0 表示放得下）。
    /// 直接由视图自身的 `intrinsicContentSize`（与 draw 相邻维护的自然宽度）推导，不复制任何字体或留白参数。
    var labelOverflowWidth: CGFloat {
        intrinsicContentSize.width - bounds.width
    }
}

extension UsageGridView {
    var overflowingLabels: [String] {
        pairs.filter { $0.labelOverflowWidth > 0 }.map { $0.labelText }
    }
}
