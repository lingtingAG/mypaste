import AppKit
import MyPasteCore

    struct SizeBadgeLayout {
        let pill: CGRect
        let sizeText: String
        let originText: String
        let sizeAttributes: [NSAttributedString.Key: Any]
        let originAttributes: [NSAttributedString.Key: Any]
        let sizeSize: CGSize
        let originSize: CGSize
        let gap: CGFloat
        let paddingX: CGFloat
    }


/// 画布上的尺寸角标、放大镜信息条与提示胶囊子视图。
/// 统一实现 `MaterialPanelContent`：关闭材质时用与旧画布 `draw` 完全一致的自绘底，开启时只画内容。
private protocol OverlayPillBase: MaterialPanelContent {
    var drawsPanelBackground: Bool { get set }
}

private extension NSView {
    func configureOverlayPillLayer() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
    }

    func drawMaterialPillEdge(radius: CGFloat) {
        UITheme.panelStroke.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        path.lineWidth = 1
        path.stroke()
    }
}

final class SizeBadgeOverlayView: NSView, OverlayPillBase {
    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
    var layoutData: SizeBadgeLayout? {
        didSet {
            let textChanged = layoutData?.sizeText != oldValue?.sizeText
                || layoutData?.originText != oldValue?.originText
            if textChanged {
                needsDisplay = true
                if let layoutData {
                    setAccessibilityLabel("\(layoutData.sizeText)，\(layoutData.originText)")
                }
            }
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureOverlayPillLayer()
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let layout = layoutData else { return }
        if drawsPanelBackground {
            UITheme.drawPanel(in: bounds, radius: UITheme.controlCornerRadius)
        } else {
            drawMaterialPillEdge(radius: UITheme.controlCornerRadius)
        }
        let textY = bounds.minY + (bounds.height - layout.sizeSize.height) / 2
        (layout.sizeText as NSString).draw(
            at: CGPoint(x: bounds.minX + layout.paddingX, y: textY),
            withAttributes: layout.sizeAttributes
        )
        (layout.originText as NSString).draw(
            at: CGPoint(x: bounds.minX + layout.paddingX + layout.sizeSize.width + layout.gap, y: textY),
            withAttributes: layout.originAttributes
        )
    }
}

final class MagnifierInfoOverlayView: NSView, OverlayPillBase {
    struct Sample {
        let color: NSColor
        let hexText: String
        let coordinateText: String
        let rgbText: String
    }

    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
    var sample: Sample? {
        didSet {
            if sample?.hexText != oldValue?.hexText
                || sample?.coordinateText != oldValue?.coordinateText
                || sample?.rgbText != oldValue?.rgbText {
                needsDisplay = true
            }
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureOverlayPillLayer()
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let sample else { return }
        let radius = UITheme.magnifierInfoCornerRadius
        if drawsPanelBackground {
            UITheme.magnifierInfoFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            UITheme.magnifierInfoStroke.setStroke()
            let border = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            border.lineWidth = 1
            border.stroke()
        } else {
            drawMaterialPillEdge(radius: radius)
        }

        let swatch = CGRect(x: 8, y: 9, width: 20, height: 20)
        sample.color.setFill()
        NSBezierPath(roundedRect: swatch, xRadius: 4, yRadius: 4).fill()
        NSColor.white.withAlphaComponent(0.3).setStroke()
        let swatchBorder = NSBezierPath(roundedRect: swatch, xRadius: 4, yRadius: 4)
        swatchBorder.lineWidth = 1
        swatchBorder.stroke()

        let textMinX: CGFloat = 34
        let textWidth = max(40, bounds.maxX - 8 - textMinX)
        let hexFont = RenderFontCache.monospacedSystemFont(size: 11.5, weight: .semibold)
        let hexAttributes: [NSAttributedString.Key: Any] = [
            .font: hexFont,
            .foregroundColor: NSColor.white,
        ]
        let metaFont = RenderFontCache.monospacedSystemFont(size: UITheme.magnifierMetaFontSize, weight: .regular)
        let metaAttributes: [NSAttributedString.Key: Any] = [
            .font: metaFont,
            .foregroundColor: UITheme.magnifierMetaText,
        ]

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds.insetBy(dx: 6, dy: 4)).addClip()
        (sample.hexText as NSString).draw(
            in: CGRect(x: textMinX, y: 4, width: textWidth, height: 14),
            withAttributes: hexAttributes
        )
        (sample.coordinateText as NSString).draw(
            in: CGRect(x: textMinX, y: 19, width: textWidth, height: 13),
            withAttributes: metaAttributes
        )
        (sample.rgbText as NSString).draw(
            in: CGRect(x: textMinX, y: 32, width: textWidth, height: 13),
            withAttributes: metaAttributes
        )
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class ToastOverlayView: NSView, OverlayPillBase {
    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
    var text: String = "" {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(text)
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureOverlayPillLayer()
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        if drawsPanelBackground {
            UITheme.drawBadge(
                text: text,
                font: font,
                textColor: NSColor.white,
                in: bounds,
                fill: UITheme.toastFill,
                radius: UITheme.toastCornerRadius,
                insets: CGSize(width: 15, height: 8.5)
            )
            return
        }
        drawMaterialPillEdge(radius: UITheme.toastCornerRadius)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let origin = CGPoint(
            x: bounds.minX + 15,
            y: bounds.minY + (bounds.height - textSize.height) / 2
        )
        (text as NSString).draw(
            at: origin,
            withAttributes: [.font: font, .foregroundColor: NSColor.white]
        )
    }
}
