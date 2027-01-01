import Foundation

/// 每日统计流水（规格 §4）：只记普通笔记，私密不计；
/// 普通笔记按编辑日记；日记笔记的字数与新建按 diaryDate 分桶
/// （见 DiaryStatEntry 的虚拟分桶，流水本身不改写）；
/// 删笔记不回扣历史；M3 之前的普通笔记没有流水，不编造、不补记。
struct DailyStat: Codable, Equatable {
    /// 自然日标识 yyyy-MM-dd（本地时区）
    var day: String
    /// 当天活跃字数：新建+编辑带来的正文非空白字符增量（删字不回扣）
    var wordDelta: Int = 0
    /// 当天新建并写出内容的笔记数
    var createdCount: Int = 0
    /// 当天编辑过的笔记 ID（去重计数用）
    var editedNoteIDs: [UUID] = []
    /// 当天待办完成净变化（勾选 +1、取消勾选 -1）
    var todoDelta: Int = 0

    var hasActivity: Bool {
        wordDelta > 0 || createdCount > 0 || !editedNoteIDs.isEmpty || todoDelta != 0
    }
}

/// 一篇日记笔记的统计记账（虚拟分桶，不改写流水）：
/// 展示统计时先从流水里扣除这篇原本按编辑日记的归属
/// （flowWordsByDay / flowCreatedDay），再把 diaryWords / diaryCreatedCount
/// 加到 diaryDay 那天——防双计，改日记日期只需改 diaryDay 柱子就移动；
/// 取消日记标记时删掉条目并把日记期间的增量落回流水，回到编辑日口径；
/// 删笔记/转私密时条目保留冻结，历史不回扣。
struct DiaryStatEntry: Codable, Equatable {
    var noteID: UUID
    /// 当前分桶日 yyyy-MM-dd（diaryDate 的自然日）
    var diaryDay: String
    /// 计入 diaryDay 的字数（标记时的字数 + 日记期间字数增量，删字不回扣）
    var diaryWords: Int = 0
    /// 计入 diaryDay 的新建篇数（0 或 1）
    var diaryCreatedCount: Int = 0
    /// 这篇在流水里原本的字数归属（按编辑日），展示时扣除防双计
    var flowWordsByDay: [String: Int] = [:]
    /// 这篇的「新建」原本记在流水的哪天（没记过为 nil），展示时扣除
    var flowCreatedDay: String? = nil
    /// 日记期间在各编辑日新增的字数；取消标记时落回流水对应日
    var diaryGainWordsByDay: [String: Int] = [:]
    /// 日记期间首次写出内容的那天；取消标记时新建落回流水该日
    var diaryCreatedFlowDay: String? = nil
}

/// 一篇普通笔记在流水里的归属记账：以后标记为日记时，
/// 靠它精确扣除流水里这篇的字数/新建，避免双计。
struct NoteStatContribution: Codable, Equatable {
    var noteID: UUID
    var flowWordsByDay: [String: Int] = [:]
    var flowCreatedDay: String? = nil
}

/// stats.json 整体结构。
struct StatsFile: Codable {
    var attributionVersion: Int = 2
    var hasUnattributedHistory: Bool = false
    var days: [DailyStat] = []
    /// 已计入「新建」的笔记 ID，防止清空重写重复计数
    var countedCreationIDs: [UUID] = []
    /// 日记分桶记账（0.4.4 起；旧 stats.json 没有此字段）
    var diaryEntries: [DiaryStatEntry] = []
    /// 普通笔记流水归属记账（0.4.4 起；旧 stats.json 没有此字段）
    var noteContributions: [NoteStatContribution] = []

    init(days: [DailyStat] = [], countedCreationIDs: [UUID] = [],
         diaryEntries: [DiaryStatEntry] = [],
         noteContributions: [NoteStatContribution] = []) {
        self.days = days
        self.countedCreationIDs = countedCreationIDs
        self.diaryEntries = diaryEntries
        self.noteContributions = noteContributions
    }

    /// 旧版 stats.json 缺新字段时按空数组解码，不丢已有流水。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attributionVersion = try c.decodeIfPresent(Int.self, forKey: .attributionVersion) ?? 1
        hasUnattributedHistory = try c.decodeIfPresent(Bool.self, forKey: .hasUnattributedHistory) ?? false
        days = try c.decodeIfPresent([DailyStat].self, forKey: .days) ?? []
        countedCreationIDs = try c.decodeIfPresent([UUID].self, forKey: .countedCreationIDs) ?? []
        diaryEntries = try c.decodeIfPresent([DiaryStatEntry].self, forKey: .diaryEntries) ?? []
        noteContributions = try c.decodeIfPresent([NoteStatContribution].self,
                                                  forKey: .noteContributions) ?? []
    }
}

enum StatsRange: String, CaseIterable {
    case day, week, month, year, all
    var label: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        case .all: return "全部"
        }
    }
}

struct StatsInput: Equatable {
    let days: [DailyStat]
    let entries: [DiaryStatEntry]
}

/// 柱状图一根柱子。
struct StatBar: Identifiable {
    let id: Int
    let label: String
    let detailLabel: String
    let words: Int
}

enum StatsMath {
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// 某范围在 offset 期（0=本期，-1=上一期）的区间；全部返回 nil 区间语义用极大区间。
    static func interval(range: StatsRange, offset: Int, now: Date = Date(),
                         calendar: Calendar = .current) -> DateInterval {
        switch range {
        case .all:
            return DateInterval(start: .distantPast, end: .distantFuture)
        case .day, .week, .month, .year:
            let component: Calendar.Component = range == .day ? .day
                : range == .week ? .weekOfYear
                : range == .month ? .month : .year
            let reference = calendar.date(byAdding: component, value: offset, to: now) ?? now
            return calendar.dateInterval(of: component, for: reference)
                ?? DateInterval(start: reference, duration: 86400)
        }
    }

    static func periodLabel(range: StatsRange, interval: DateInterval) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        switch range {
        case .day: f.dateFormat = "M月d日"
        case .week: f.dateFormat = "M月d日起一周"
        case .month: f.dateFormat = "yyyy年M月"
        case .year: f.dateFormat = "yyyy年"
        case .all: return "全部"
        }
        return f.string(from: interval.start)
    }

    /// 分桶：日=当天一根、周/月按天、年按月、全部按年。
    /// 标签口径（用户定版）：周标周几、月柱不标日期、年标月份。
    static func bars(range: StatsRange, interval: DateInterval,
                     days: [DailyStat], calendar: Calendar = .current) -> [StatBar] {
        let byDay = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        func words(on date: Date) -> Int { byDay[dayKey(for: date, calendar: calendar)]?.wordDelta ?? 0 }

        switch range {
        case .day:
            let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"
            return [StatBar(id: 0, label: f.string(from: interval.start), detailLabel: f.string(from: interval.start),
                            words: words(on: interval.start))]
        case .week, .month:
            var result: [StatBar] = []
            var cursor = calendar.startOfDay(for: interval.start)
            let weekday = DateFormatter(); weekday.locale = Locale(identifier: "zh_CN"); weekday.dateFormat = "E"
            let full = DateFormatter(); full.locale = Locale(identifier: "zh_CN"); full.dateFormat = "M月d日"
            var index = 0
            while cursor < interval.end {
                result.append(StatBar(
                    id: index,
                    label: range == .week ? weekday.string(from: cursor) : "",
                    detailLabel: full.string(from: cursor),
                    words: words(on: cursor)))
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
                index += 1
            }
            return result
        case .year:
            var sums: [Int: Int] = [:]
            for stat in days {
                guard let date = date(fromDayKey: stat.day, calendar: calendar),
                      date >= interval.start && date < interval.end else { continue }
                sums[calendar.component(.month, from: date), default: 0] += stat.wordDelta
            }
            return (1...12).map {
                StatBar(id: $0, label: "\($0)月", detailLabel: "\($0)月", words: sums[$0] ?? 0)
            }
        case .all:
            var sums: [Int: Int] = [:]
            for stat in days {
                guard let date = date(fromDayKey: stat.day, calendar: calendar) else { continue }
                sums[calendar.component(.year, from: date), default: 0] += stat.wordDelta
            }
            if sums.isEmpty {
                let year = calendar.component(.year, from: Date())
                return [StatBar(id: year, label: "\(year)", detailLabel: "\(year)年", words: 0)]
            }
            return sums.keys.sorted().map {
                StatBar(id: $0, label: "\($0)", detailLabel: "\($0)年", words: sums[$0] ?? 0)
            }
        }
    }

    static func totalWords(days: [DailyStat], interval: DateInterval,
                           calendar: Calendar = .current) -> Int {
        days.reduce(0) { sum, stat in
            guard let date = date(fromDayKey: stat.day, calendar: calendar),
                  date >= interval.start && date < interval.end else { return sum }
            return sum + stat.wordDelta
        }
    }

    static func totalCreated(days: [DailyStat], interval: DateInterval,
                             calendar: Calendar = .current) -> Int {
        days.reduce(0) { sum, stat in
            guard let date = date(fromDayKey: stat.day, calendar: calendar),
                  date >= interval.start && date < interval.end else { return sum }
            return sum + stat.createdCount
        }
    }

    /// 有效统计日 = 流水 − 日记原流水归属 + 日记按 diaryDay 分桶。
    /// 扣除后字数/新建钳制不为负（历史日记的归属是估算时防扣穿）；
    /// 待办与编辑记录不参与分桶，原样保留。
    static func effectiveDays(flowDays: [DailyStat],
                              diaryEntries: [DiaryStatEntry]) -> [DailyStat] {
        guard !diaryEntries.isEmpty else { return flowDays }
        var byDay: [String: DailyStat] = [:]
        for stat in flowDays { byDay[stat.day] = stat }
        func stat(for day: String) -> DailyStat { byDay[day] ?? DailyStat(day: day) }
        for entry in diaryEntries {
            for (day, words) in entry.flowWordsByDay where words != 0 {
                var s = stat(for: day)
                s.wordDelta -= words
                byDay[day] = s
            }
            if let createdDay = entry.flowCreatedDay {
                var s = stat(for: createdDay)
                s.createdCount -= 1
                byDay[createdDay] = s
            }
            if entry.diaryWords != 0 || entry.diaryCreatedCount != 0 {
                var s = stat(for: entry.diaryDay)
                s.wordDelta += entry.diaryWords
                s.createdCount += entry.diaryCreatedCount
                byDay[entry.diaryDay] = s
            }
        }
        return byDay.values.map { stat in
            var s = stat
            s.wordDelta = max(0, s.wordDelta)
            s.createdCount = max(0, s.createdCount)
            return s
        }.sorted { $0.day < $1.day }
    }
}
