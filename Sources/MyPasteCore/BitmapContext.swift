import CoreGraphics

/// 位图上下文的统一创建方式。
///
/// `8bpc + premultipliedLast + bytesPerRow 由系统选` 这套参数在 8 处各写了一遍：
/// 哪一处漏了 alpha 语义或写错色彩空间，只在特定尺寸或特定背景上才暴露，
/// 而且症状是「边缘半透明」「颜色偏了」这种很难归因的问题。
public enum BitmapContext {
    public static func make(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
