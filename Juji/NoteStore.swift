import Foundation
import UIKit
import ImageIO
import LocalAuthentication

/// 本地数据层：Documents/notes.json + Documents/images/<noteID>/。
/// 自动保存防抖 0.5 秒；退后台由 ContentView 调 flush() 立即落盘，杀后台不丢。
@MainActor
final class NoteStore: ObservableObject {
    @Published var notes: [Note] = []
    @Published var tags: [Tag] = []
    @Published private(set) var mediaLibrary = MediaLibrary()
    @Published private(set) var mediaLoadError: String?
    var mediaRecords: [MediaRecord] { mediaLibrary.records }
    var mediaURL: URL { documentsURL.appendingPathComponent(MediaFile.filename) }
    /// c 路恢复：onOpenURL 收到外部分享文件后的提示（ContentView 弹窗）。
    @Published var incomingBackupNotice: String?
    @Published var incomingBackupURL: URL?
    /// 每日统计流水（M3，只记普通笔记；普通按编辑日，日记见 diaryStatEntries 分桶）
    @Published private(set) var statsDays: [DailyStat] = []
    /// 日记分桶记账：展示时从流水扣除原归属、按 diaryDate 加回，防双计
    @Published private(set) var diaryStatEntries: [DiaryStatEntry] = []
    private var countedCreationIDs: Set<UUID> = []
    /// 普通笔记在流水里的归属（标记日记时精确扣除用）
    private var noteContributions: [NoteStatContribution] = []
    @Published private(set) var hasUnattributedHistory = false
    private var attributionVersion = 2

    /// 展示用有效统计日（柱状图/本期字数/本期新建/记录天数/分享图统一口径）
    var effectiveStatsDays: [DailyStat] {
        StatsMath.effectiveDays(flowDays: statsDays, diaryEntries: diaryStatEntries)
    }

    // MARK: 私密状态（M2）
    /// 私密笔记只在解锁且解密成功后驻留内存，锁定即清空；不跨启动保留。
    @Published private(set) var privateNotes: [Note] = []
    @Published private(set) var isPrivateUnlocked = false
    /// 解密/密钥类错误：界面报错用，此时禁止保存私密文件，绝不覆盖原文件。
    @Published private(set) var privateLoadError: String?
    @Published private(set) var privateSaveError: String?
    @Published private(set) var privateUnlockError: String?
    /// 本次解锁是否已成功解密（false 时私密列表/新建/转入全部禁用）。
    private(set) var privateLoaded = false

    private var saveTask: Task<Void, Never>?
    private var privateSaveTask: Task<Void, Never>?

    /// 数据目录。默认 App Documents；单元测试注入临时目录，不碰真实数据。
    let documentsURL: URL
    var libraryURL: URL { documentsURL.appendingPathComponent("notes.json") }
    var imagesRootURL: URL { documentsURL.appendingPathComponent("images", isDirectory: true) }
    var privateURL: URL { documentsURL.appendingPathComponent("private.json.enc") }
    var recoveryBlocked: Bool {
        FileManager.default.fileExists(atPath: documentsURL.appendingPathComponent(".rollback").path)
    }

    init(documentsURL: URL? = nil) {
        self.documentsURL = documentsURL
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        load()
    }

    /// 搜索普通笔记（标题/正文/待办/标签名）。私密笔记不在 notes 里，
    /// 解锁与否都不进搜索结果（SearchView 与单元测试共用此入口）。
    func searchNotes(query: String) -> [Note] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return sortedNotes.filter { note in
            if note.isEmptyContent { return false }
            if note.displayTitle.lowercased().contains(q) { return true }
            if note.body.lowercased().contains(q) { return true }
            if note.todos.contains(where: { $0.text.lowercased().contains(q) }) { return true }
            return note.tagIDs.contains { tagID in
                tag(id: tagID)?.name.lowercased().contains(q) == true
            }
        }
    }

    // MARK: - 读写

    var statsURL: URL { documentsURL.appendingPathComponent("stats.json") }

    private func load() {
        guard !recoveryBlocked else { return }
        loadMedia()
        loadStats()
        guard let data = try? Data(contentsOf: libraryURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let lib = try? decoder.decode(NoteLibrary.self, from: data) else { return }
        // 顺手清掉历史空笔记
        notes = lib.notes.filter { !$0.isEmptyContent }
        tags = lib.tags
        reconcileDiaryStatEntries()
    }

    private func loadStats() {
        guard let data = try? Data(contentsOf: statsURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(StatsFile.self, from: data) else { return }
        statsDays = file.days
        countedCreationIDs = Set(file.countedCreationIDs)
        diaryStatEntries = file.diaryEntries
        noteContributions = file.noteContributions
        attributionVersion = file.attributionVersion
        hasUnattributedHistory = file.hasUnattributedHistory
    }

    func saveStatsNow() {
        try? persistStatsNow()
    }

    private func persistStatsNow() throws {
        guard !recoveryBlocked else { throw PrivateVaultError.writeFailed("需要检查回滚数据") }
        var file = StatsFile(days: statsDays.sorted { $0.day < $1.day },
                             countedCreationIDs: Array(countedCreationIDs),
                             diaryEntries: diaryStatEntries,
                             noteContributions: noteContributions)
        file.hasUnattributedHistory = hasUnattributedHistory
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: statsURL, options: [.atomic])
    }

    // MARK: - 统计记账（普通按编辑日流水；日记按 diaryDate 虚拟分桶）

    private func flowStatIndex(forDay key: String) -> Int {
        if let found = statsDays.firstIndex(where: { $0.day == key }) { return found }
        statsDays.append(DailyStat(day: key))
        return statsDays.count - 1
    }

    private func contributionIndex(for noteID: UUID) -> Int {
        if let found = noteContributions.firstIndex(where: { $0.noteID == noteID }) {
            return found
        }
        noteContributions.append(NoteStatContribution(noteID: noteID))
        return noteContributions.count - 1
    }

    /// 把一次普通口径增量记入流水，并同步记归属（供日后标记日记扣除）。
    private func recordFlow(noteID: UUID, wordGain: Int, todoDelta: Int,
                            isCreation: Bool, edited: Bool) {
        guard wordGain > 0 || todoDelta != 0 || isCreation || edited else { return }
        let key = StatsMath.dayKey(for: Date())
        let idx = flowStatIndex(forDay: key)
        statsDays[idx].wordDelta += wordGain
        statsDays[idx].todoDelta += todoDelta
        if isCreation {
            statsDays[idx].createdCount += 1
            countedCreationIDs.insert(noteID)
        }
        if edited && !statsDays[idx].editedNoteIDs.contains(noteID) {
            statsDays[idx].editedNoteIDs.append(noteID)
        }
        if wordGain > 0 || isCreation {
            let cIdx = contributionIndex(for: noteID)
            if wordGain > 0 {
                noteContributions[cIdx].flowWordsByDay[key, default: 0] += wordGain
            }
            if isCreation {
                noteContributions[cIdx].flowCreatedDay = key
            }
        }
    }

    /// 只移动有逐篇归属证据的流水；旧版未知归属保留原日，不猜测创建日。
    private func makeDiaryEntry(for note: Note) -> DiaryStatEntry {
        let flowWords = noteContributions.first { $0.noteID == note.id }?.flowWordsByDay ?? [:]
        let attributed = flowWords.values.reduce(0, +)
        if note.wordCount > attributed { hasUnattributedHistory = true }
        let flowCreatedDay = noteContributions.first { $0.noteID == note.id }?.flowCreatedDay
        return DiaryStatEntry(
            noteID: note.id,
            diaryDay: StatsMath.dayKey(for: note.diaryDate ?? note.createdAt),
            diaryWords: attributed,
            diaryCreatedCount: flowCreatedDay == nil ? 0 : 1,
            flowWordsByDay: flowWords,
            flowCreatedDay: flowCreatedDay)
    }

    /// 取已有条目，没有就按当前笔记状态补建（历史日记首次纳入分桶）。
    @discardableResult
    private func ensureDiaryEntry(for note: Note) -> Int {
        if let found = diaryStatEntries.firstIndex(where: { $0.noteID == note.id }) {
            return found
        }
        diaryStatEntries.append(makeDiaryEntry(for: note))
        return diaryStatEntries.count - 1
    }

    /// 取消日记标记：日记期间的增量/新建落回流水编辑日，删条目后
    /// 原流水归属自动恢复展示，回到创建/编辑口径，不双计也不丢失。
    private func removeDiaryEntry(noteID: UUID) {
        guard let idx = diaryStatEntries.firstIndex(where: { $0.noteID == noteID }) else { return }
        let entry = diaryStatEntries.remove(at: idx)
        for (day, words) in entry.diaryGainWordsByDay where words > 0 {
            statsDays[flowStatIndex(forDay: day)].wordDelta += words
            let cIdx = contributionIndex(for: noteID)
            noteContributions[cIdx].flowWordsByDay[day, default: 0] += words
        }
        if let createdDay = entry.diaryCreatedFlowDay {
            statsDays[flowStatIndex(forDay: createdDay)].createdCount += 1
            let cIdx = contributionIndex(for: noteID)
            if noteContributions[cIdx].flowCreatedDay == nil {
                noteContributions[cIdx].flowCreatedDay = createdDay
            }
        }
    }

    /// 启动/恢复后对齐：现有普通日记补建条目并同步分桶日；
    /// 已明确取消标记的普通笔记移除条目（增量落回流水）；
    /// 已删/已转私密的条目不在普通列表里，保留冻结不回扣。
    private func reconcileDiaryStatEntries() {
        var changed = false
        if attributionVersion < 2 {
            // 移除旧版推算归属，保留已证实流水和日记期间的独立增量。
            for i in diaryStatEntries.indices {
                let known = noteContributions.first { $0.noteID == diaryStatEntries[i].noteID }
                let words = known?.flowWordsByDay ?? [:]
                let sum = words.values.reduce(0, +) + diaryStatEntries[i].diaryGainWordsByDay.values.reduce(0, +)
                if diaryStatEntries[i].diaryWords != sum { hasUnattributedHistory = true }
                diaryStatEntries[i].flowWordsByDay = words
                diaryStatEntries[i].flowCreatedDay = known?.flowCreatedDay
                diaryStatEntries[i].diaryWords = sum
                diaryStatEntries[i].diaryCreatedCount = known?.flowCreatedDay != nil || diaryStatEntries[i].diaryCreatedFlowDay != nil ? 1 : 0
            }
            attributionVersion = 2
            changed = true
        }
        for note in notes {
            if note.isDiary {
                let hadEntry = diaryStatEntries.contains { $0.noteID == note.id }
                let idx = ensureDiaryEntry(for: note)
                let day = StatsMath.dayKey(for: note.diaryDate ?? note.createdAt)
                if diaryStatEntries[idx].diaryDay != day {
                    diaryStatEntries[idx].diaryDay = day
                    changed = true
                }
                if !hadEntry { changed = true }
            } else if diaryStatEntries.contains(where: { $0.noteID == note.id }) {
                removeDiaryEntry(noteID: note.id)
                changed = true
            }
        }
        if changed { saveStatsNow() }
    }

    /// 统计记录（只在普通笔记 update 时调用，私密不计）。
    /// 普通→普通：流水；普通→日记：先记流水再建分桶条目扣除；
    /// 日记→日记：字数增量/新建进分桶，待办仍记流水编辑日；
    /// 日记→普通：条目增量落回流水后按普通记本次。
    private func recordStats(old: Note, new: Note) {
        let wordGain = max(0, new.wordCount - old.wordCount)
        let todoDelta = new.doneTodoCount - old.doneTodoCount
        let contentChanged = new.body != old.body || new.todos != old.todos
            || new.imageNames != old.imageNames
        let isCreation = old.isEmptyContent && !new.isEmptyContent
            && !countedCreationIDs.contains(new.id)

        switch (old.isDiary, new.isDiary) {
        case (false, false):
            recordFlow(noteID: new.id, wordGain: wordGain, todoDelta: todoDelta,
                       isCreation: isCreation, edited: contentChanged)
        case (false, true):
            recordFlow(noteID: new.id, wordGain: wordGain, todoDelta: todoDelta,
                       isCreation: isCreation, edited: contentChanged)
            let idx = ensureDiaryEntry(for: new)
            diaryStatEntries[idx].diaryDay =
                StatsMath.dayKey(for: new.diaryDate ?? new.createdAt)
        case (true, true):
            let idx = ensureDiaryEntry(for: old)
            diaryStatEntries[idx].diaryDay =
                StatsMath.dayKey(for: new.diaryDate ?? new.createdAt)
            if wordGain > 0 {
                diaryStatEntries[idx].diaryWords += wordGain
                diaryStatEntries[idx]
                    .diaryGainWordsByDay[StatsMath.dayKey(for: Date()), default: 0] += wordGain
            }
            if isCreation {
                diaryStatEntries[idx].diaryCreatedCount = 1
                diaryStatEntries[idx].diaryCreatedFlowDay = StatsMath.dayKey(for: Date())
                countedCreationIDs.insert(new.id)
            }
            if todoDelta != 0 {
                recordFlow(noteID: new.id, wordGain: 0, todoDelta: todoDelta,
                           isCreation: false, edited: false)
            }
        case (true, false):
            _ = ensureDiaryEntry(for: old)
            removeDiaryEntry(noteID: new.id)
            recordFlow(noteID: new.id, wordGain: wordGain, todoDelta: todoDelta,
                       isCreation: isCreation, edited: contentChanged)
        }
    }

    /// 记录天数：有效统计日里有活动的不同自然日数
    /// （日记按 diaryDate 算一天，与柱状图口径一致）。
    var recordDayCount: Int { effectiveStatsDays.filter { $0.hasActivity }.count }
    /// 待办完成数：普通笔记当前已勾选总数（与实际对得上）。
    var doneTodoTotal: Int {
        notes.filter { !$0.isEmptyContent }.reduce(0) { $0 + $1.doneTodoCount }
    }
    var visibleNoteCount: Int { notes.filter { !$0.isEmptyContent }.count }


    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func flush() {
        saveTask?.cancel()
        saveNow()
        flushPrivate()
    }

    func prepareBackupData() throws {
        saveTask?.cancel()
        privateSaveTask?.cancel()
        try persistNormalLibrary(NoteLibrary(notes: notes.filter { !$0.isEmptyContent }, tags: tags))
        try persistStatsNow()
        try saveMediaLibrary()
        if privateLoaded && !savePrivateNow() {
            throw PrivateVaultError.writeFailed(privateSaveError ?? "私密写入失败")
        }
    }

    private func saveNow() {
        guard !recoveryBlocked else { return }
        let lib = NoteLibrary(notes: notes.filter { !$0.isEmptyContent }, tags: tags)
        try? persistNormalLibrary(lib)
        saveStatsNow()
        try? saveMediaLibrary()
    }

    private func persistNormalLibrary(_ lib: NoteLibrary) throws {
        guard !recoveryBlocked else { throw PrivateVaultError.writeFailed("需要检查回滚数据") }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(lib).write(to: libraryURL, options: [.atomic])
    }

    // MARK: - 笔记操作

    /// 列表排序：置顶优先，其余按更新时间倒序。
    var sortedNotes: [Note] {
        notes.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func note(id: UUID) -> Note? { notes.first { $0.id == id } }

    @discardableResult
    func createNote() -> Note {
        let note = Note()
        notes.insert(note, at: 0)
        return note
    }

    /// 编辑页回写：内容变化才刷新 updatedAt，并防抖保存。
    func update(_ note: Note) {
        guard let idx = notes.firstIndex(where: { $0.id == note.id }) else { return }
        var new = note
        let old = notes[idx]
        if new.body != old.body || new.todos != old.todos
            || new.imageNames != old.imageNames || new.tagIDs != old.tagIDs
            || new.isDiary != old.isDiary || new.diaryDate != old.diaryDate {
            new.updatedAt = Date()
        }
        notes[idx] = new
        recordStats(old: old, new: new)
        scheduleSave()
    }

    func togglePin(id: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[idx].isPinned.toggle()
        scheduleSave()
    }

    func delete(id: UUID) {
        notes.removeAll { $0.id == id }
        // 日记分桶条目保留冻结：删笔记不回扣历史柱子
        noteContributions.removeAll { $0.noteID == id }
        try? FileManager.default.removeItem(at: imageDir(noteID: id))
        scheduleSave()
    }

    /// 编辑页退出时清理空笔记。
    func cleanupIfEmpty(id: UUID) {
        guard let note = note(id: id), note.isEmptyContent else { return }
        delete(id: id)
    }

    // MARK: - 标签操作

    func tag(id: UUID) -> Tag? { tags.first { $0.id == id } }

    @discardableResult
    func createTag(name: String) -> Tag? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = tags.first(where: { $0.name == trimmed }) { return existing }
        let tag = Tag(name: trimmed)
        tags.append(tag)
        scheduleSave()
        return tag
    }

    func renameTag(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = tags.firstIndex(where: { $0.id == id }) else { return }
        tags[idx].name = trimmed
        scheduleSave()
    }

    /// 删标签不删笔记，只摘掉引用。
    func deleteTag(id: UUID) {
        tags.removeAll { $0.id == id }
        for i in notes.indices {
            notes[i].tagIDs.removeAll { $0 == id }
        }
        // 私密未解锁时磁盘上的引用先留着，解锁后卡片不显示已删标签即可，不为删标签去解密
        if privateLoaded {
            for i in privateNotes.indices {
                privateNotes[i].tagIDs.removeAll { $0 == id }
            }
            schedulePrivateSave()
        }
        scheduleSave()
    }

    // MARK: - 私密笔记（M2）

    var sortedPrivateNotes: [Note] {
        privateNotes.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func privateNote(id: UUID) -> Note? { privateNotes.first { $0.id == id } }

    /// 面容解锁（纯生物识别，照 M0 探针已验证写法）；成功后解密加载。
    /// 解密失败不算解锁失败：进入私密页显示错误，原文件不覆盖。
    func requestUnlockPrivate() {
        guard !isPrivateUnlocked else { return }
        privateUnlockError = nil
        let context = LAContext()
        context.localizedFallbackTitle = "" // 纯生物识别，不给密码回退
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                        error: &authError) else {
            privateUnlockError = "这台设备暂时用不了面容识别：\(authError?.localizedDescription ?? "未知原因")"
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                               localizedReason: "验证身份以打开私密笔记") { [weak self] success, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if success {
                    self.isPrivateUnlocked = true
                    self.attemptLoadPrivate()
                } else {
                    let nsError = error as NSError?
                    if nsError?.code == LAError.userCancel.rawValue {
                        self.privateUnlockError = "已取消验证，点按钮可重试。"
                    } else {
                        self.privateUnlockError = "面容验证未通过：\(nsError?.localizedDescription ?? "未知原因")，可重试。"
                    }
                }
            }
        }
    }

    /// 解锁后（或错误页点重试）解密加载私密文件。
    func attemptLoadPrivate() {
        guard isPrivateUnlocked else { return }
        do {
            let loaded = try PrivateVault.loadNotes(from: privateURL).filter { !$0.isEmptyContent }
            try PrivateVault.encryptImages(for: loaded, root: imagesRootURL)
            privateNotes = loaded
            privateLoaded = true
            privateLoadError = nil
        } catch {
            privateNotes = []
            privateLoaded = false
            privateLoadError = error.localizedDescription
        }
    }

    /// 锁定：先落盘，再清内存。切后台、切走私密栏、手动锁定都走这里。
    func lockPrivate() {
        flushPrivate()
        ThumbnailCache.shared.removeAll()
        privateNotes = []
        isPrivateUnlocked = false
        privateLoaded = false
        privateLoadError = nil
        privateUnlockError = nil
    }

    func flushPrivate() {
        privateSaveTask?.cancel()
        savePrivateNow()
    }

    private func schedulePrivateSave() {
        privateSaveTask?.cancel()
        privateSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.savePrivateNow()
        }
    }

    /// 只有本次已成功解密才允许写私密文件，防止错误状态下覆盖原文件。
    @discardableResult
    private func savePrivateNow() -> Bool {
        guard privateLoaded, !recoveryBlocked else { return false }
        do {
            try PrivateVault.saveNotes(privateNotes.filter { !$0.isEmptyContent },
                                       to: privateURL)
            privateSaveError = nil
            return true
        } catch {
            privateSaveError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func createPrivateNote() -> Note? {
        guard privateLoaded else { return nil }
        let note = Note()
        privateNotes.insert(note, at: 0)
        return note
    }

    func updatePrivate(_ note: Note) {
        guard privateLoaded,
              let idx = privateNotes.firstIndex(where: { $0.id == note.id }) else { return }
        var new = note
        let old = privateNotes[idx]
        if new.body != old.body || new.todos != old.todos
            || new.imageNames != old.imageNames || new.tagIDs != old.tagIDs
            || new.isDiary != old.isDiary || new.diaryDate != old.diaryDate {
            new.updatedAt = Date()
        }
        privateNotes[idx] = new
        schedulePrivateSave()
    }

    func togglePrivatePin(id: UUID) {
        guard privateLoaded,
              let idx = privateNotes.firstIndex(where: { $0.id == id }) else { return }
        privateNotes[idx].isPinned.toggle()
        schedulePrivateSave()
    }

    func deletePrivate(id: UUID) {
        guard privateLoaded else { return }
        privateNotes.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: imageDir(noteID: id))
        schedulePrivateSave()
    }

    func cleanupPrivateIfEmpty(id: UUID) {
        guard let note = privateNote(id: id), note.isEmptyContent else { return }
        deletePrivate(id: id)
    }

    // MARK: 转入 / 转出
    // 顺序原则：目标文件先写成功，再从来源移除；中途崩溃最坏是两边各一份，不丢数据。
    // 图片目录按 noteID 存放、与普通/私密无关，转入转出不搬文件，引用保持一致。

    private func matchesStoredNote(_ lhs: Note, _ rhs: Note) -> Bool {
        // ISO8601 落盘会舍去子秒，不能直接拿解码后的 Date 做内存 Equatable 比较。
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let left = try? encoder.encode(lhs), let right = try? encoder.encode(rhs) else { return false }
        return left == right
    }

    /// 普通 → 私密。私密未解锁时直接解密磁盘文件追加后重新加密，不驻留内存。
    /// 返回 nil 表示成功，否则为可直接显示的错误文案。
    func transferToPrivate(id: UUID) -> String? {
        guard let note = note(id: id), !note.isEmptyContent else {
            return "这篇笔记是空的，不用转私密。"
        }
        if privateLoaded {
            if let existing = privateNotes.first(where: { $0.id == id }), !matchesStoredNote(existing, note) {
                return "私密里有同 ID 的不同内容，已保留两边，请先核对。"
            }
            let alreadyStored = privateNotes.contains { $0.id == id }
            if !alreadyStored { privateNotes.insert(note, at: 0) }
            guard savePrivateNow() else {
                if !alreadyStored { privateNotes.removeAll { $0.id == id } }
                return privateSaveError ?? "转入私密失败，笔记仍在普通列表。"
            }
        } else if isPrivateUnlocked {
            // 已解锁但解密失败：绝不覆盖原私密文件
            return privateLoadError ?? "私密文件暂时打不开，不能转入，原文件未被覆盖。"
        } else {
            do {
                var diskNotes = try PrivateVault.loadNotes(from: privateURL)
                if let existing = diskNotes.first(where: { $0.id == id }), !matchesStoredNote(existing, note) {
                    return "私密里有同 ID 的不同内容，已保留两边，请先核对。"
                }
                if !diskNotes.contains(where: { $0.id == id }) { diskNotes.insert(note, at: 0) }
                try PrivateVault.saveNotes(diskNotes, to: privateURL)
            } catch {
                return error.localizedDescription
            }
        }
        do {
            try PrivateVault.encryptImages(for: [note], root: imagesRootURL)
            ThumbnailCache.shared.removeAll()
        } catch {
            return "私密正文已保存，图片加密未完成；普通原件暂保留，请重试：\(error.localizedDescription)"
        }
        let remaining = notes.filter { $0.id != id && !$0.isEmptyContent }
        do { try persistNormalLibrary(NoteLibrary(notes: remaining, tags: tags)) }
        catch { return "私密副本已保存，普通原件移除失败，已保留两边：\(error.localizedDescription)" }
        saveTask?.cancel()
        notes.removeAll { $0.id == id }
        saveStatsNow()
        return nil
    }

    /// 私密 → 普通（只能在已解锁状态操作）。
    func transferToNormal(id: UUID) -> String? {
        if privateNote(id: id)?.mediaRecord != nil { return transferMediaToNormal(id: id) }
        guard privateLoaded, let note = privateNote(id: id) else {
            return "私密笔记未解锁，不能转出。"
        }
        guard !notes.contains(where: { $0.id == id }) else {
            return "普通列表里已经有这篇了。"
        }
        // 先确认所有图片可解密，再转出；图片暂保持密文，提交成功后才解密落盘。
        do {
            for name in note.imageNames { _ = try imageData(noteID: id, name: name) }
        } catch { return "图片无法读取，未转出：\(error.localizedDescription)" }
        do { try persistNormalLibrary(NoteLibrary(notes: [note] + notes.filter { !$0.isEmptyContent }, tags: tags)) }
        catch { return "普通笔记写入失败，私密原件保留：\(error.localizedDescription)" }
        saveTask?.cancel()
        notes.insert(note, at: 0)
        privateNotes.removeAll { $0.id == id }
        guard savePrivateNow() else {
            // 私密文件没写成：回滚两边，保持原样
            notes.removeAll { $0.id == id }
            flush()
            privateNotes.insert(note, at: 0)
            return privateSaveError ?? "转出失败，笔记仍在私密里。"
        }
        // 普通笔记读取支持密文，解密落盘失败也不丢图；下次查看仍可读。
        var imageConversionFailed = false
        for name in note.imageNames {
            do {
                let data = try imageData(noteID: id, name: name)
                try data.write(to: imageURL(noteID: id, name: name), options: [.atomic])
            } catch { imageConversionFailed = true }
        }
        // 转回普通成功后对齐分桶：日记同步 diaryDate，
        // 私密期间取消标记的增量落回流水
        reconcileDiaryStatEntries()
        flush()
        if imageConversionFailed {
            return "笔记已转回普通，部分图片解除加密写入未完成；仍可凭本机密钥查看，导出备份会按普通图片处理。请保留原密钥。"
        }
        return nil
    }

    // MARK: 按范围分发（编辑页共用）

    func note(id: UUID, scope: NoteScope) -> Note? {
        scope == .privateNote ? privateNote(id: id) : note(id: id)
    }

    func update(_ note: Note, scope: NoteScope) {
        if scope == .privateNote { updatePrivate(note) } else { update(note) }
    }

    /// 日记改日期专用：原地改 diaryDate 并立即落盘（不走 0.5 秒防抖），
    /// 改完返回列表卡片立即显示新日期，杀后台/重启也不丢。
    func setDiaryDate(id: UUID, date: Date, scope: NoteScope) {
        switch scope {
        case .normal:
            guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
            notes[idx].diaryDate = date
            notes[idx].isDiary = true
            notes[idx].updatedAt = Date()
            // 统计柱子随日记日期移动：同步分桶日（flush 内 saveStatsNow 落盘）
            let entryIdx = ensureDiaryEntry(for: notes[idx])
            diaryStatEntries[entryIdx].diaryDay = StatsMath.dayKey(for: date)
            flush()
        case .privateNote:
            guard privateLoaded,
                  let idx = privateNotes.firstIndex(where: { $0.id == id }) else { return }
            privateNotes[idx].diaryDate = date
            privateNotes[idx].isDiary = true
            privateNotes[idx].updatedAt = Date()
            flushPrivate()
        }
    }

    func togglePin(id: UUID, scope: NoteScope) {
        if scope == .privateNote { togglePrivatePin(id: id) } else { togglePin(id: id) }
    }

    func cleanupIfEmpty(id: UUID, scope: NoteScope) {
        if scope == .privateNote { cleanupPrivateIfEmpty(id: id) } else { cleanupIfEmpty(id: id) }
    }

    /// 列表层清理全部空笔记。只在列表 path 为空（真正回到列表、无编辑页）时调用；
    /// 切 tab 时编辑页还在栈里，绝不能在这里删正在编辑的空笔记（白屏 bug 根因）。
    func cleanupEmptyNotes(scope: NoteScope) {
        switch scope {
        case .normal:
            let emptyIDs = notes.filter { $0.isEmptyContent }.map { $0.id }
            guard !emptyIDs.isEmpty else { return }
            notes.removeAll { emptyIDs.contains($0.id) }
            scheduleSave()
        case .privateNote:
            guard privateLoaded else { return }
            let emptyIDs = privateNotes.filter { $0.isEmptyContent }.map { $0.id }
            guard !emptyIDs.isEmpty else { return }
            privateNotes.removeAll { emptyIDs.contains($0.id) }
            schedulePrivateSave()
        }
    }

    // MARK: - 图片

    func imageDir(noteID: UUID) -> URL {
        imagesRootURL.appendingPathComponent(noteID.uuidString, isDirectory: true)
    }

    // MARK: - 存储占用 / 孤儿图片清理（M4）

    nonisolated static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in en {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// 只删 images/ 下不属于任何笔记的目录。私密文件存在但未解锁解密时
    /// 无法确认归属，直接拒绝清理，绝不误删私密图片。
    func cleanupOrphanImages() -> String {
        if FileManager.default.fileExists(atPath: privateURL.path) && !privateLoaded {
            return "私密笔记尚未解锁，无法确认图片归属，已跳过清理。先到私密页解锁后再清理。"
        }
        let known = Set(notes.map { $0.id.uuidString } + privateNotes.map { $0.id.uuidString } + mediaRecords.map { $0.id.uuidString })
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: imagesRootURL, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for dir in dirs where !known.contains(dir.lastPathComponent) {
            if (try? fm.removeItem(at: dir)) != nil { removed += 1 }
        }
        return removed == 0 ? "没有孤儿图片，数据很干净。" : "已清理 \(removed) 个孤儿图片文件夹。"
    }

    func imageURL(noteID: UUID, name: String) -> URL {
        imageDir(noteID: noteID).appendingPathComponent(name)
    }

    func canReadImage(noteID: UUID) -> Bool {
        notes.contains { $0.id == noteID } || mediaRecords.contains { $0.id == noteID }
            || (privateLoaded && privateNotes.contains { $0.id == noteID })
    }

    func imageData(noteID: UUID, name: String) throws -> Data {
        guard canReadImage(noteID: noteID) else { throw PrivateVaultError.keyMissing }
        return try Self.readImage(at: imageURL(noteID: noteID, name: name), identity: "\(noteID.uuidString)/\(name)")
    }

    nonisolated static func readImage(at url: URL, identity: String) throws -> Data {
        let data = try Data(contentsOf: url)
        if PrivateVault.isEncryptedImage(data) { return try PrivateVault.decryptImage(data, identity: identity) }
        return data
    }

    func migratePrivateImages() throws {
        guard !recoveryBlocked else { throw PrivateVaultError.writeFailed("需要先恢复回滚数据") }
        let stored = try PrivateVault.loadNotes(from: privateURL)
        try PrivateVault.encryptImages(for: stored, root: imagesRootURL)
        ThumbnailCache.shared.removeAll()
    }

    /// 入库即压缩：长边 ≤2048、JPEG 0.8（规格 §7）。返回文件名。
    func saveImage(data: Data, noteID: UUID) -> String? {
        guard let jpeg = Self.prepareImageData(data) else { return nil }
        return savePreparedImage(jpeg, noteID: noteID)
    }

    func importImage(data: Data, noteID: UUID) async -> String? {
        let jpeg = await Task.detached(priority: .userInitiated) { Self.prepareImageData(data) }.value
        guard !Task.isCancelled, let jpeg else { return nil }
        return savePreparedImage(jpeg, noteID: noteID)
    }

    nonisolated static func prepareImageData(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)
    }

    private func savePreparedImage(_ jpeg: Data, noteID: UUID) -> String? {
        guard canReadImage(noteID: noteID) else { return nil }
        let dir = imageDir(noteID: noteID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        do {
            let isPrivate = privateNotes.contains { $0.id == noteID }
            if isPrivate { guard savePrivateNow() else { return nil } }
            let payload: Data
            if isPrivate { payload = try PrivateVault.encryptImage(jpeg, identity: "\(noteID.uuidString)/\(name)") }
            else { payload = jpeg }
            try payload.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
            return name
        } catch {
            return nil
        }
    }

    func deleteImage(noteID: UUID, name: String) {
        try? FileManager.default.removeItem(at: imageURL(noteID: noteID, name: name))
        ThumbnailCache.shared.removeAll()
    }

}

/// 缩略图降采样缓存：列表滚动不反复解码原图。
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var generation = 0
    init() { cache.totalCostLimit = 24 * 1024 * 1024 }
    func removeAll() {
        lock.lock()
        generation += 1
        cache.removeAllObjects()
        lock.unlock()
    }

    func remove(key: String) { cache.removeObject(forKey: key as NSString) }

    func thumbnail(url: URL, key: String, maxPixel: CGFloat, cacheAllowed: Bool = true) -> UIImage? {
        lock.lock()
        let token = generation
        lock.unlock()
        let cacheKey = "\(key)@\(Int(maxPixel))" as NSString
        if cacheAllowed, let cached = cache.object(forKey: cacheKey) { return cached }
        guard let data = try? NoteStore.readImage(at: url, identity: key),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = UIImage(cgImage: cg)
        lock.lock()
        if cacheAllowed && token == generation { cache.setObject(image, forKey: cacheKey, cost: cg.bytesPerRow * cg.height) }
        lock.unlock()
        return image
    }
}


extension NoteStore {
    private func loadMedia() {
        guard FileManager.default.fileExists(atPath: mediaURL.path) else {
            mediaLibrary = MediaLibrary(); mediaLoadError = nil; return
        }
        do {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let library = try decoder.decode(MediaLibrary.self, from: Data(contentsOf: mediaURL))
            guard library.isValid else { throw PrivateVaultError.badFormat }
            mediaLibrary = library; mediaLoadError = nil
        } catch { mediaLoadError = "书影数据未能读取，已停止写入原文件：\(error.localizedDescription)" }
    }

    private func writeMediaLibrary(_ library: MediaLibrary) throws {
        guard !recoveryBlocked, mediaLoadError == nil, library.isValid else { throw PrivateVaultError.badFormat }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(library).write(to: mediaURL, options: [.atomic])
    }

    func saveMediaLibrary() throws { try writeMediaLibrary(mediaLibrary) }

    func setMediaAutoDiary(_ enabled: Bool) throws {
        var library = mediaLibrary; library.autoDiary = enabled
        try writeMediaLibrary(library); mediaLibrary = library
    }

    func mediaRecord(id: UUID, scope: NoteScope = .normal) -> MediaRecord? {
        scope == .normal ? mediaRecords.first { $0.id == id } : privateNote(id: id)?.mediaRecord
    }

    /// 编辑完成显式提交，封面先写新文件；旧封面等元数据成功后再移除。
    func saveMediaRecord(_ draft: MediaRecord, coverJPEG: Data? = nil, scope: NoteScope = .normal) throws {
        guard draft.isValid, !recoveryBlocked else { throw PrivateVaultError.badFormat }
        guard !notes.contains(where: { $0.id == draft.id }) else { throw PrivateVaultError.badFormat }
        if scope == .normal, privateLoaded, privateNotes.contains(where: { $0.id == draft.id }) {
            throw PrivateVaultError.writeFailed("私密仍有同 ID 副本，请先完成转移再编辑")
        }
        if scope == .privateNote, mediaRecords.contains(where: { $0.id == draft.id }) {
            throw PrivateVaultError.writeFailed("普通书影仍有同 ID 副本，请先完成转移再编辑")
        }
        var record = draft; record.updatedAt = Date()
        let previous = mediaRecord(id: record.id, scope: scope)
        // 日记落盘失败后的编辑草稿可能没有最新关联信息，不能抹掉稳定 ID。
        if let previous {
            record.linkedNoteID = previous.linkedNoteID
            record.completionNotePending = previous.completionNotePending
        }
        if let coverJPEG {
            let name = UUID().uuidString + ".jpg"
            try FileManager.default.createDirectory(at: imageDir(noteID: record.id), withIntermediateDirectories: true)
            let payload: Data
            if scope == .privateNote {
                guard privateLoaded else { throw PrivateVaultError.keyMissing }
                payload = try PrivateVault.encryptImage(coverJPEG, identity: "\(record.id.uuidString)/\(name)")
            } else { payload = coverJPEG }
            try payload.write(to: imageURL(noteID: record.id, name: name), options: [.atomic, .completeFileProtection])
            record.coverName = name
        }
        do {
            if scope == .privateNote {
                guard privateLoaded, let index = privateNotes.firstIndex(where: { $0.id == record.id }) else { throw PrivateVaultError.keyMissing }
                let original = privateNotes[index]
                privateNotes[index] = noteForMedia(record)
                guard savePrivateNow() else {
                    privateNotes[index] = original
                    throw PrivateVaultError.writeFailed(privateSaveError ?? "私密书影未保存")
                }
            } else {
                var library = mediaLibrary
                if let index = library.records.firstIndex(where: { $0.id == record.id }) { library.records[index] = record }
                else { library.records.insert(record, at: 0) }
                try writeMediaLibrary(library); mediaLibrary = library
            }
        } catch {
            if coverJPEG != nil, let name = record.coverName { try? FileManager.default.removeItem(at: imageURL(noteID: record.id, name: name)) }
            throw error
        }
        if let old = previous?.coverName, old != record.coverName { deleteImage(noteID: record.id, name: old) }
        if scope == .normal && mediaLibrary.autoDiary && record.status == .finished
            && (record.linkedNoteID == nil || record.completionNotePending == true) {
            try createCompletionNote(for: record)
        }
    }

    private func createCompletionNote(for record: MediaRecord) throws {
        // 先持久化稳定 ID 与 pending；笔记落盘失败时下次保存沿用同 ID 重试。
        let noteID = record.linkedNoteID ?? UUID()
        var linked = record; linked.linkedNoteID = noteID; linked.completionNotePending = true
        var library = mediaLibrary
        guard let index = library.records.firstIndex(where: { $0.id == record.id }) else { return }
        library.records[index] = linked
        try writeMediaLibrary(library); mediaLibrary = library
        if !notes.contains(where: { $0.id == noteID }) {
            let empty = Note(id: noteID)
            var note = empty
            var textRecord = record; textRecord.coverName = nil
            note.body = textRecord.markdown(); note.isDiary = true
            note.diaryDate = record.finishDate ?? Date()
            try persistNormalLibrary(NoteLibrary(notes: [note] + notes.filter { !$0.isEmptyContent }, tags: tags))
            notes.insert(note, at: 0)
            recordStats(old: empty, new: note)
        }
        try persistStatsNow()
        library = mediaLibrary
        library.records[index].completionNotePending = false
        try writeMediaLibrary(library); mediaLibrary = library
    }

    private func noteForMedia(_ record: MediaRecord) -> Note {
        var note = Note(id: record.id, createdAt: record.createdAt)
        note.title = "\(record.kind.title) · \(record.title)"
        note.body = record.markdown(); note.updatedAt = record.updatedAt
        note.imageNames = record.imageNames; note.mediaRecord = record
        return note
    }

    func deleteMediaRecord(id: UUID) throws {
        var library = mediaLibrary; library.records.removeAll { $0.id == id }
        try writeMediaLibrary(library); mediaLibrary = library
        // 如果转入私密曾中断，保留可能仍被私密副本引用的图片，交孤儿清理处理。
        if !FileManager.default.fileExists(atPath: privateURL.path) {
            try? FileManager.default.removeItem(at: imageDir(noteID: id))
        }
        ThumbnailCache.shared.removeAll()
    }

    func transferMediaToPrivate(id: UUID) throws {
        guard let record = mediaRecord(id: id), !recoveryBlocked else { throw PrivateVaultError.badFormat }
        guard mediaLoadError == nil else { throw PrivateVaultError.badFormat }
        if isPrivateUnlocked && !privateLoaded {
            throw PrivateVaultError.writeFailed(privateLoadError ?? "私密解密未完成，不能转入")
        }
        if let linked = record.linkedNoteID, notes.contains(where: { $0.id == linked }) {
            if let message = transferToPrivate(id: linked) { throw PrivateVaultError.writeFailed(message) }
        }
        var secrets: [Note]
        if privateLoaded { secrets = privateNotes }
        else { secrets = try PrivateVault.loadNotes(from: privateURL) }
        if let existing = secrets.first(where: { $0.id == id }) {
            guard existing.mediaRecord?.id == record.id, existing.body == record.markdown() else {
                throw PrivateVaultError.writeFailed("私密存在不同内容的同 ID 记录，请先核对")
            }
        } else { secrets.insert(noteForMedia(record), at: 0) }
        try PrivateVault.saveNotes(secrets.filter { !$0.isEmptyContent }, to: privateURL)
        try PrivateVault.encryptImages(for: [noteForMedia(record)], root: imagesRootURL)
        if privateLoaded { privateNotes = secrets }
        var library = mediaLibrary; library.records.removeAll { $0.id == id }
        try writeMediaLibrary(library); mediaLibrary = library
        ThumbnailCache.shared.removeAll()
    }

    private func transferMediaToNormal(id: UUID) -> String? {
        guard privateLoaded, let note = privateNote(id: id), let record = note.mediaRecord else { return "请先解锁" }
        if let existing = mediaRecord(id: id), !matchesStoredNote(noteForMedia(existing), noteForMedia(record)) {
            return "书影页已有同 ID 的不同内容，请先核对"
        }
        do {
            for name in note.imageNames { _ = try imageData(noteID: id, name: name) }
            var library = mediaLibrary
            if !library.records.contains(where: { $0.id == id }) { library.records.insert(record, at: 0) }
            try writeMediaLibrary(library); mediaLibrary = library
            privateNotes.removeAll { $0.id == id }
            guard savePrivateNow() else {
                privateNotes.insert(note, at: 0)
                throw PrivateVaultError.writeFailed("普通副本已保存，私密副本移除失败，已保留两边")
            }
            if let name = record.coverName {
                let plain = try imageData(noteID: id, name: name)
                try plain.write(to: imageURL(noteID: id, name: name), options: [.atomic])
            }
            ThumbnailCache.shared.removeAll()
            return nil
        } catch { return error.localizedDescription }
    }

    /// 备份恢复后重新加载普通数据与统计，私密强制锁定。
    func reloadAfterRestore() {
        lockPrivate()
        notes = []
        tags = []
        statsDays = []
        diaryStatEntries = []
        countedCreationIDs = []
        noteContributions = []
        attributionVersion = 2
        hasUnattributedHistory = false
        mediaLibrary = MediaLibrary()
        mediaLoadError = nil
        load()
    }
}
