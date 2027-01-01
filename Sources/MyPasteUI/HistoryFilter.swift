import Foundation
import MyPasteCore

/// 历史窗口关键词过滤：按文件名、日期时间、像素尺寸、文件大小做多词 AND 匹配。
/// 全部在主线程调用，DateFormatter 只在本类型内缓存复用。
@MainActor
enum HistoryFilter {
    private static let shortDateFormatter: DateFormatter = makeFormatter("MM-dd HH:mm")
    private static let fullDateFormatter: DateFormatter = makeFormatter("yyyy-MM-dd HH:mm")
    private static let slashDateFormatter: DateFormatter = makeFormatter("yyyy/MM/dd HH:mm")
    private static let timeFormatter: DateFormatter = makeFormatter("HH:mm")

    static func tokenize(_ query: String) -> [String] {
        query.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0 == "，" || $0 == "," })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    static func matches(entry: HistoryEntry, query: String) -> Bool {
        let tokens = tokenize(query)
        guard !tokens.isEmpty else { return true }
        return matches(entry: entry, tokens: tokens)
    }

    static func filtered(_ entries: [HistoryEntry], query: String) -> [HistoryEntry] {
        let tokens = tokenize(query)
        guard !tokens.isEmpty else { return entries }
        return entries.filter { matches(entry: $0, tokens: tokens) }
    }

    private static func matches(entry: HistoryEntry, tokens: [String]) -> Bool {
        let haystack = searchableText(for: entry)
        return tokens.allSatisfy { haystack.contains($0) }
    }

    /// 每条记录落盘后元数据不再变化：按 id 缓存搜索文本，
    /// 避免每次键入都按记录重算 4 个日期格式与字节数格式。
    private static var haystackCache: [String: String] = [:]
    private static let haystackCacheLimit = 2048

    private static func searchableText(for entry: HistoryEntry) -> String {
        if let cached = haystackCache[entry.id] { return cached }
        var parts = [
            entry.url.lastPathComponent.lowercased(),
            shortDateFormatter.string(from: entry.createdAt),
            fullDateFormatter.string(from: entry.createdAt),
            slashDateFormatter.string(from: entry.createdAt),
            timeFormatter.string(from: entry.createdAt),
            ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file).lowercased(),
        ]
        if let size = entry.pixelSize {
            let w = Int(size.width), h = Int(size.height)
            parts.append("\(w) \(h) \(w)×\(h) \(w)x\(h) \(w) × \(h)")
        }
        let text = parts.joined(separator: " ")
        if haystackCache.count >= haystackCacheLimit { haystackCache.removeAll(keepingCapacity: true) }
        haystackCache[entry.id] = text
        return text
    }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
}
