import Foundation

/// 橘记数据模型（照需求规格 §4）。纯本地存储，不联网。
struct Note: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String = ""
    var body: String = ""
    var tagIDs: [UUID] = []
    var todos: [TodoItem] = []
    var imageNames: [String] = []
    var isPinned: Bool = false
    var isDiary: Bool = false
    var diaryDate: Date? = nil
    var createdAt: Date
    var updatedAt: Date
    /// 书影转私密后与笔记一同 AES-GCM 加密；旧笔记缺字段解码为 nil。
    var mediaRecord: MediaRecord? = nil

    init(id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    /// 空笔记：无正文、无待办、无图片（标签/置顶不算内容），不保存。
    var isEmptyContent: Bool {
        body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && todos.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            && imageNames.isEmpty
    }

    /// 卡片标题：显式标题优先，否则正文首个非空行。
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        for line in body.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { return s }
        }
        if !todos.isEmpty { return "待办清单" }
        if !imageNames.isEmpty { return "图片笔记" }
        return "无标题笔记"
    }

    /// 卡片正文预览：去掉标题行后的剩余文字。
    var previewText: String {
        var lines = body.components(separatedBy: .newlines)
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let idx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                lines.remove(at: idx)
            }
        }
        return lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var doneTodoCount: Int { todos.filter { $0.isDone }.count }

    /// 字数：正文非空白字符数。
    var wordCount: Int { body.filter { !$0.isWhitespace }.count }
}

struct TodoItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var text: String = ""
    var isDone: Bool = false
    var doneAt: Date? = nil
}

struct Tag: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
}

/// notes.json 的整体结构：普通笔记 + 标签。
struct NoteLibrary: Codable {
    var notes: [Note] = []
    var tags: [Tag] = []
}

/// 笔记所在区域：普通（notes.json 明文）/ 私密（private.json.enc 加密）。
enum NoteScope: Equatable {
    case normal
    case privateNote
}
