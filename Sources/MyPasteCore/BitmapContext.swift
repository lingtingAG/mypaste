import CoreGraphics

/// 位图上下文的统一创建方式。
///
/// `8bpc + premultipliedLast + bytesPerRow 由系统选` 这套参数在 8 处各写了一遍：
/// 哪一处漏了 alpha 语义或写错色彩空间，只在特定尺寸或特定背景上才暴露，
/// 而且症状是「边缘半透明」「颜色偏了」这种很难归因的问题。
public enum BitmapContext {
    public static func make(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        make(width: width, height: height, colorSpace: colorSpace, data: nil, bytesPerRow: 0)
    }

    /// 调用方自备像素缓冲时使用（单像素取色复用同一个 1×1 缓冲）。
    public static func make(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        data: UnsafeMutableRawPointer?,
        bytesPerRow: Int
    ) -> CGContext? {
        CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
