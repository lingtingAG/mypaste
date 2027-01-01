import CoreGraphics
import Foundation

/// 录制画面的像素尺寸。`isNative` 为 false 时流配置必须缩放，否则同尺寸只会裁切。
public struct RecordingPixelSize: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let isNative: Bool

    public init(width: Int, height: Int, isNative: Bool) {
        self.width = width
        self.height = height
        self.isNative = isNative
    }
}

/// 录屏分辨率档位：原始像素，或把短边缩到 1440 / 1080 / 720。
public enum RecordingResolution: String, CaseIterable, Codable, Sendable {
    case native
    case p1440
    case p1080
    case p720

    public var title: String {
        switch self {
        case .native: return "原始分辨率"
        case .p1440: return "1440p"
        case .p1080: return "1080p"
        case .p720: return "720p"
        }
    }

    /// 短边上限（像素）；原始分辨率不限制。
    private var shortSideLimit: Int? {
        switch self {
        case .native: return nil
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720: return 720
        }
    }

    /// 屏幕逻辑尺寸 × 缩放 → 录制像素尺寸，保持屏幕宽高比。
    /// 档位只缩小不放大：短边已不超过上限时保持原始像素。
    /// 宽高都取偶数，视频编码器不接受奇数边。
    public func pixelSize(screenSize: CGSize, scale: CGFloat) -> RecordingPixelSize {
        let nativeWidth = max(1, Int((screenSize.width * scale).rounded()))
        let nativeHeight = max(1, Int((screenSize.height * scale).rounded()))
        let shortSide = min(nativeWidth, nativeHeight)
        let ratio: Double
        if let limit = shortSideLimit, shortSide > limit {
            ratio = Double(limit) / Double(shortSide)
        } else {
            ratio = 1
        }
        let width = Self.even(Int((Double(nativeWidth) * ratio).rounded()))
        let height = Self.even(Int((Double(nativeHeight) * ratio).rounded()))
        return RecordingPixelSize(
            width: width,
            height: height,
            isNative: width == nativeWidth && height == nativeHeight
        )
    }

    private static func even(_ value: Int) -> Int { max(2, value - value % 2) }
}

/// 录制时长的显示文本：`mm:ss`，满一小时后 `h:mm:ss`。
public enum RecordingDuration {
    public static func text(seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remaining = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remaining)
        }
        return String(format: "%02d:%02d", minutes, remaining)
    }
}
