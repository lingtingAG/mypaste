import Foundation

/// 营销版本与构建号的单一来源。`scripts/build_app.sh` 打包时写入 Info.plist。
public enum AppVersion {
    public static let marketing = "1.4.0"
    public static let build = "2"
}
