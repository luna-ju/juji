import Foundation

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case book, movie, series, anime
    var id: String { rawValue }
    var title: String {
        switch self { case .book: return "书"; case .movie: return "电影"; case .series: return "剧集"; case .anime: return "动漫" }
    }
    var progressUnit: String { self == .book ? "页" : "集" }
    var symbol: String {
        switch self { case .book: return "book.closed"; case .movie: return "film"; case .series: return "tv"; case .anime: return "sparkles.tv" }
    }
}

enum MediaStatus: String, Codable, CaseIterable, Identifiable {
    case planned, active, finished, dropped
    var id: String { rawValue }
    var title: String {
        switch self { case .planned: return "想看"; case .active: return "在看"; case .finished: return "看完"; case .dropped: return "弃了" }
    }
}

struct MediaCredit: Codable, Equatable, Hashable {
    var source: String
    var url: String
    var notice: String
}

struct MediaRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: MediaKind = .book
    var title = ""
    var coverName: String? = nil
    var creator = ""
    var status: MediaStatus = .planned
    var rating = 0 // 0 未评分，1...5 自己评分，与外部评分分开
    var startDate: Date? = nil
    var finishDate: Date? = nil
    var progress = 0
    var totalProgress = 0
    var platform = ""
    var tags: [String] = []
    var review = ""
    var quotes = ""
    var rewatchCount = 0
    var year: Int? = nil
    var externalRating = ""
    var synopsis = ""
    var sourceURL = ""
    var credits: [MediaCredit] = []
    var linkedNoteID: UUID? = nil
    /// 可重试的日记提交标记；缺字段的早期草稿按 nil 读取。
    var completionNotePending: Bool? = nil
    var createdAt = Date()
    var updatedAt = Date()

    var imageNames: [String] { coverName.map { [$0] } ?? [] }
    var stars: String { rating == 0 ? "未评分" : String(repeating: "★", count: min(5, max(0, rating))) }
    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (0...5).contains(rating) && progress >= 0 && totalProgress >= 0 && rewatchCount >= 0
            && (totalProgress == 0 || progress <= totalProgress)
            && (startDate == nil || finishDate == nil || startDate! <= finishDate!)
            && imageNames.allSatisfy(MediaFile.safeName)
    }

    func markdown() -> String {
        func date(_ value: Date?) -> String { value.map { StatsMath.dayKey(for: $0) } ?? "未填" }
        var lines = ["# \(title)", "", "- 类型：\(kind.title)", "- 作者 / 导演：\(creator)",
                     "- 状态：\(status.title)", "- 我的评分：\(stars)", "- 年份：\(year.map(String.init) ?? "未填")",
                     "- 开始：\(date(startDate))", "- 看完：\(date(finishDate))",
                     "- 进度：\(progress) / \(totalProgress == 0 ? "未知" : String(totalProgress)) \(kind.progressUnit)",
                     "- 平台：\(platform)", "- 标签：\(tags.joined(separator: "、"))", "- 重看：\(rewatchCount) 次",
                     "- 外部评分：\(externalRating)", "- 来源：\(sourceURL)", "", "## 短评", "", review,
                     "", "## 摘抄金句", "", quotes, "", "## 简介", "", synopsis]
        if let coverName { lines += ["", "![封面](images/\(id.uuidString)/\(coverName))"] }
        for credit in credits { lines += ["", "资料来源：\(credit.source) · \(credit.url)", credit.notice] }
        return lines.joined(separator: "\n")
    }
}

struct MediaLibrary: Codable {
    var schemaVersion = 1
    var records: [MediaRecord] = []
    var autoDiary = false
    var isValid: Bool {
        schemaVersion == 1 && records.allSatisfy(\.isValid) && Set(records.map(\.id)).count == records.count
    }
}

enum MediaFile {
    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("..") && !name.contains("/") && !name.contains("\\") && !name.contains(":")
    }
    static let filename = "media.json"
}

struct MediaSummary {
    let records: [MediaRecord]
    let interval: DateInterval
    var finished: [MediaRecord] {
        records.filter { record in
            guard record.status == .finished, let date = record.finishDate else { return false }
            return date >= interval.start && date < interval.end
        }
    }
    var ratings: [Int] { (1...5).map { score in finished.filter { $0.rating == score }.count } }
    var unrated: Int { finished.filter { $0.rating == 0 }.count }
    var kinds: [Int] { MediaKind.allCases.map { kind in finished.filter { $0.kind == kind }.count } }
    var ordered: [MediaRecord] { finished.sorted { ($0.finishDate ?? .distantPast) > ($1.finishDate ?? .distantPast) } }
}
