import SwiftUI
import PhotosUI

// MARK: - 书影列表
//
// 注意：本文件各视图的 body 已刻意拆成多个小计算属性 / 子视图，
// 避免 Swift 编译器对单个超大表达式 type-check 超时
// （"compiler unable to type-check expression in reasonable time"）。
// 拆分只改变表达式结构，不改变界面与行为；新增内容请继续拆，不要把大块塞回 body。

struct MediaLibraryView: View {
    @EnvironmentObject private var store: NoteStore
    @State private var query = ""
    @State private var kind: MediaKind?
    @State private var status: MediaStatus?
    @State private var year: Int?
    @AppStorage("media.grid") private var grid = true
    @State private var sortByRating = false
    @State private var newRecord: MediaRecord?
    @State private var deleteRecord: MediaRecord?
    @State private var message: String?
    @State private var showSources = false

    private func matches(_ record: MediaRecord) -> Bool {
        let kindOK: Bool = kind == nil || record.kind == kind
        let statusOK: Bool = status == nil || record.status == status
        let yearOK: Bool = year == nil || record.year == year
        let queryOK: Bool = query.isEmpty
            || record.title.localizedStandardContains(query)
            || record.creator.localizedStandardContains(query)
        return kindOK && statusOK && yearOK && queryOK
    }

    private var records: [MediaRecord] {
        let filtered: [MediaRecord] = store.mediaRecords.filter { matches($0) }
        return filtered.sorted { (a: MediaRecord, b: MediaRecord) -> Bool in
            if sortByRating && a.rating != b.rating { return a.rating > b.rating }
            if a.finishDate != b.finishDate {
                let aDate: Date = a.finishDate ?? .distantPast
                let bDate: Date = b.finishDate ?? .distantPast
                return aDate > bDate
            }
            return a.updatedAt > b.updatedAt
        }
    }

    var body: some View {
        NavigationStack {
            libraryWithAlerts
        }
    }

    // 分层挂修饰符，每层只加一小段链，避免单个表达式过长。
    private var libraryBase: some View {
        ScrollView {
            scrollContent
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("书影")
        .tabTitleDisplayMode()
        .searchable(text: $query, prompt: "标题或作者 / 导演")
        .toolbar { libraryToolbar }
    }

    private var libraryWithOverlay: some View {
        libraryBase
            .overlay(alignment: .bottomTrailing) { addButton }
    }

    private var libraryWithSheets: some View {
        libraryWithOverlay
            .sheet(item: $newRecord) { record in
                NavigationStack { MediaEditorView(record: record) }
            }
            .sheet(isPresented: $showSources) {
                NavigationStack { CatalogSettingsView() }
            }
    }

    private var libraryWithAlerts: some View {
        libraryWithSheets
            .alert("删除书影？", isPresented: deleteAlertPresented) {
                Button("取消", role: .cancel) { deleteRecord = nil }
                Button("删除", role: .destructive) { confirmDelete() }
            } message: {
                Text("书影记录会删除，已生成的看完笔记保留。")
            }
            .alert("操作提示", isPresented: messageAlertPresented) {
                Button("知道了", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
    }

    private var deleteAlertPresented: Binding<Bool> {
        Binding(get: { deleteRecord != nil }, set: { if !$0 { deleteRecord = nil } })
    }

    private var messageAlertPresented: Binding<Bool> {
        Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    }

    private func confirmDelete() {
        if let record = deleteRecord {
            do { try store.deleteMediaRecord(id: record.id) } catch { message = error.localizedDescription }
        }
        deleteRecord = nil
    }

    private var scrollContent: some View {
        VStack(spacing: 16) {
            filters
            recordsContent
        }
        .padding(16)
        .padding(.bottom, 90)
    }

    @ViewBuilder
    private var recordsContent: some View {
        if let error = store.mediaLoadError {
            Text(error).foregroundStyle(.red)
        } else if records.isEmpty {
            emptyState
        } else if grid {
            gridContent
        } else {
            listContent
        }
    }

    private var emptyTitle: String {
        query.isEmpty ? "记下看过的世界" : "没有找到记录"
    }

    private var emptyState: some View {
        ContentUnavailableView(
            emptyTitle,
            systemImage: "books.vertical",
            description: Text("点 + 手动记录，或搜索资料带入。封面保存后离线可看。")
        )
    }

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 100), spacing: 14)]
    }

    private var gridContent: some View {
        LazyVGrid(columns: gridColumns, spacing: 20) {
            ForEach(records) { record in
                gridCell(record)
            }
        }
    }

    private func gridCell(_ record: MediaRecord) -> some View {
        NavigationLink { MediaEditorView(record: record) } label: {
            gridCellLabel(record)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("删除记录", role: .destructive) { deleteRecord = record }
        }
    }

    private func gridCellLabel(_ record: MediaRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaCover(record: record, width: 100, height: 142)
            Text(record.title).font(.subheadline.weight(.medium)).lineLimit(2)
            Text("\(record.stars) · \(record.status.title)").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var listContent: some View {
        LazyVStack(spacing: 12) {
            ForEach(records) { record in
                listRow(record)
            }
        }
    }

    private func listRow(_ record: MediaRecord) -> some View {
        NavigationLink { MediaEditorView(record: record) } label: { MediaRow(record: record) }
            .buttonStyle(.plain)
            .contextMenu {
                Button("删除记录", role: .destructive) { deleteRecord = record }
            }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                libraryMenuItems
            } label: {
                Image(systemName: "ellipsis")
            }
        }
    }

    @ViewBuilder
    private var libraryMenuItems: some View {
        Toggle("封面墙", isOn: $grid)
        Toggle("优先按我的评分排序", isOn: $sortByRating)
        Toggle("看完自动生成日记", isOn: autoDiaryBinding)
        Button("数据源与 API 配置") { showSources = true }
        NavigationLink("书影统计与分享") { MediaStatisticsView() }
    }

    private var autoDiaryBinding: Binding<Bool> {
        Binding(
            get: { store.mediaLibrary.autoDiary },
            set: { (value: Bool) in
                do { try store.setMediaAutoDiary(value) } catch { message = error.localizedDescription }
            }
        )
    }

    private var addButton: some View {
        Button { newRecord = MediaRecord() } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 42, height: 42)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.blue)
        .accessibilityLabel("新增书影")
        .padding(.trailing, 20)
        .padding(.bottom, 16)
        .disabled(store.mediaLoadError != nil)
    }

    private var filters: some View {
        HStack {
            kindMenu
            statusMenu
            yearMenu
            Spacer(minLength: 0)
        }
    }

    private var kindMenu: some View {
        Menu {
            Button("全部类型") { kind = nil }
            ForEach(MediaKind.allCases) { item in
                Button(item.title) { kind = item }
            }
        } label: {
            Text(kind?.title ?? "类型")
        }
        .buttonStyle(.glass)
    }

    private var statusMenu: some View {
        Menu {
            Button("全部状态") { status = nil }
            ForEach(MediaStatus.allCases) { item in
                Button(item.title) { status = item }
            }
        } label: {
            Text(status?.title ?? "状态")
        }
        .buttonStyle(.glass)
    }

    private var availableYears: [Int] {
        let years: [Int] = store.mediaRecords.compactMap(\.year)
        return Array(Set(years)).sorted(by: >)
    }

    private var yearMenuLabel: String {
        year.map(String.init) ?? "年份"
    }

    private var yearMenu: some View {
        Menu {
            Button("全部发行年份") { year = nil }
            ForEach(availableYears, id: \.self) { value in
                Button(String(value)) { year = value }
            }
        } label: {
            Text(yearMenuLabel)
        }
        .buttonStyle(.glass)
    }
}

// MARK: - 封面

struct MediaCover: View {
    @EnvironmentObject private var store: NoteStore
    let record: MediaRecord
    var width: CGFloat = 68
    var height: CGFloat = 96
    @State private var image: UIImage?

    var body: some View {
        coverStack
            .frame(width: width, height: height)
            .clipped()
            .clipShape(.rect(cornerRadius: 10))
            .task(id: taskID) { await loadCover() }
            .onChange(of: store.isPrivateUnlocked) { _, unlocked in
                if !unlocked && store.mediaRecord(id: record.id) == nil { image = nil }
            }
    }

    private var taskID: String {
        "\(record.id)/\(record.coverName ?? "")/\(store.isPrivateUnlocked)"
    }

    private var coverStack: some View {
        ZStack {
            Rectangle().fill(Color.blue.opacity(0.06))
            coverForeground
        }
    }

    @ViewBuilder
    private var coverForeground: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: record.kind.symbol)
                .font(.title2)
                .foregroundStyle(.blue.opacity(0.5))
        }
    }

    private func loadCover() async {
        image = nil
        guard let name = record.coverName, store.canReadImage(noteID: record.id) else { return }
        let url: URL = store.imageURL(noteID: record.id, name: name)
        let key: String = "\(record.id.uuidString)/\(name)"
        let allowCache: Bool = store.mediaRecord(id: record.id) != nil
        let maxPixel: CGFloat = max(width, height) * 3
        let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
            ThumbnailCache.shared.thumbnail(url: url, key: key, maxPixel: maxPixel, cacheAllowed: allowCache)
        }.value
        guard !Task.isCancelled, store.canReadImage(noteID: record.id) else { return }
        image = loaded
    }
}

// MARK: - 列表行

private struct MediaRow: View {
    let record: MediaRecord

    var body: some View {
        HStack(spacing: 14) {
            MediaCover(record: record)
            rowText
            Spacer(minLength: 0)
        }
        .padding(12)
        .noteSurface()
    }

    private var rowText: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.title).font(.headline).lineLimit(2)
            Text(record.creator).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Text("\(record.kind.title) · \(record.status.title) · \(record.stars)")
                .font(.caption)
                .foregroundStyle(.blue)
            finishDateText
        }
    }

    @ViewBuilder
    private var finishDateText: some View {
        if let date = record.finishDate {
            Text(date, format: .dateTime.year().month().day())
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 书影编辑

struct MediaEditorView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.dismiss) private var dismiss
    let scope: NoteScope
    @State private var draft: MediaRecord
    @State private var original: MediaRecord
    @State private var coverJPEG: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var showSearch = false
    @State private var showTransfer = false
    @State private var showDiscard = false
    @State private var message: String?
    @State private var busy = false
    @State private var shareImage: ShareImageItem?
    @State private var shareFile: ShareFileItem?
    @State private var privateShare = false
    @State private var shareText = false

    init(record: MediaRecord, scope: NoteScope = .normal) {
        self.scope = scope
        _draft = State(initialValue: record)
        _original = State(initialValue: record)
    }

    private var isDirty: Bool {
        draft != original || coverJPEG != nil
    }

    private var isLockedPrivate: Bool {
        scope == .privateNote && !store.isPrivateUnlocked
    }

    private var editorTitle: String {
        draft.title.isEmpty ? "新增书影" : draft.title
    }

    private var tags: Binding<String> {
        Binding(
            get: { draft.tags.joined(separator: "，") },
            set: { (value: String) in
                let separators = CharacterSet(charactersIn: ",，、")
                let parts: [String] = value.components(separatedBy: separators)
                let cleaned: [String] = parts
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                draft.tags = Array(Set(cleaned)).sorted()
            }
        )
    }

    var body: some View {
        editorWithChangeHandlers
    }

    // 分层挂修饰符，每层只加一小段链，避免单个表达式过长。
    @ViewBuilder
    private var editorContent: some View {
        if isLockedPrivate {
            ContentUnavailableView("私密已锁定", systemImage: "lock")
        } else {
            form
        }
    }

    private var editorBase: some View {
        editorContent
            .navigationTitle(editorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(isDirty)
            .toolbar { editorToolbar }
            .interactiveDismissDisabled(isDirty)
    }

    private var editorWithSheets: some View {
        editorBase
            .sheet(isPresented: $showSearch) { searchSheet }
            .sheet(item: $shareImage) { item in StatsSharePreviewView(image: item.image) }
            .sheet(item: $shareFile) { item in ShareSheet(items: [item.url]) }
            .sheet(isPresented: $shareText) { ShareSheet(items: [draft.markdown()]) }
    }

    private var editorWithAlertAndDiscard: some View {
        editorWithSheets
            .alert("操作提示", isPresented: messageAlertPresented) {
                Button("知道了", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
            .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscard, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
    }

    private var editorWithDialogs: some View {
        editorWithAlertAndDiscard
            .confirmationDialog(transferDialogTitle, isPresented: $showTransfer, titleVisibility: .visible) {
                Button(transferButtonTitle) { transfer() }
            } message: {
                Text(transferMessage)
            }
            .confirmationDialog("分享私密书影？", isPresented: $privateShare, titleVisibility: .visible) {
                Button("生成明文分享卡") { makeCard() }
                Button("导出明文 Markdown") { exportText() }
                Button("分享明文文本") { if save(close: false) { shareText = true } }
            } message: {
                Text("分享内容将以明文离开私密区，封面、标题、评分与短评可能被接收方保留。")
            }
    }

    private var editorWithChangeHandlers: some View {
        editorWithDialogs
            .onChange(of: store.isPrivateUnlocked) { _, unlocked in
                handleLockChange(unlocked: unlocked)
            }
            .onChange(of: photoItem) { _, item in
                handlePhotoItem(item)
            }
    }

    private var messageAlertPresented: Binding<Bool> {
        Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    }

    private var transferDialogTitle: String {
        scope == .normal ? "转入私密？" : "转回书影？"
    }

    private var transferButtonTitle: String {
        scope == .normal ? "保存并转入私密" : "保存并转回书影"
    }

    private var transferMessage: String {
        if scope == .normal {
            return "记录与封面将加密；关联的自动看完笔记也会转私密。普通备份和书影统计不再包含该记录。"
        }
        return "转回后会出现在书影页并参与书影统计。已转私密的关联笔记继续保留在私密。"
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("返回") {
                if isDirty { showDiscard = true } else { dismiss() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("保存") { save(close: true) }
                .disabled(!draft.isValid || busy)
        }
    }

    private var searchSheet: some View {
        NavigationStack {
            CatalogSearchView(kind: draft.kind) { hit, imageData, notice in
                applySearchHit(hit, imageData: imageData, notice: notice)
            }
        }
    }

    private func applySearchHit(_ hit: CatalogHit, imageData: Data?, notice: String?) {
        let existing: MediaRecord = draft
        draft.kind = hit.record.kind
        draft.title = hit.record.title
        draft.creator = hit.record.creator
        draft.year = hit.record.year
        draft.externalRating = hit.record.externalRating
        draft.synopsis = hit.record.synopsis
        draft.sourceURL = hit.record.sourceURL
        draft.credits = hit.record.credits
        draft.platform = hit.record.platform
        draft.totalProgress = hit.record.totalProgress
        let mergedTags: [String] = existing.tags + hit.record.tags
        draft.tags = Array(Set(mergedTags)).sorted()
        if let imageData { coverJPEG = imageData }
        showSearch = false
        if let notice { message = notice }
    }

    private func handleLockChange(unlocked: Bool) {
        guard scope == .privateNote && !unlocked else { return }
        draft = MediaRecord()
        original = draft
        coverJPEG = nil
        shareImage = nil
        shareFile = nil
        shareText = false
        showSearch = false
        showTransfer = false
        privateShare = false
        photoItem = nil
        dismiss()
    }

    private func handlePhotoItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            busy = true
            defer { busy = false; photoItem = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CatalogError.message("未能读取相册封面")
                }
                let prepared: Data? = await Task.detached(priority: .userInitiated) {
                    NoteStore.prepareImageData(data)
                }.value
                guard scope == .normal || store.isPrivateUnlocked else { return }
                guard let prepared else { throw CatalogError.message("封面格式不支持") }
                coverJPEG = prepared
            } catch {
                message = error.localizedDescription
            }
        }
    }

    // MARK: 表单（每个 Section 独立计算属性）

    private var form: some View {
        Form {
            infoSection
            recordSection
            reviewSection
            quotesSection
            externalSection
            actionsSection
        }
    }

    private var infoSection: some View {
        Section("资料") {
            kindPicker
            searchButton
            coverRow
            TextField("标题（必填）", text: $draft.title).accessibilityIdentifier("mediaTitle")
            TextField("作者 / 导演", text: $draft.creator)
            TextField("发行年份", text: yearBinding).keyboardType(.numberPad)
            TextField("平台来源", text: $draft.platform)
            TextField("来源链接", text: $draft.sourceURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
        }
    }

    private var kindPicker: some View {
        Picker("类型", selection: $draft.kind) {
            ForEach(MediaKind.allCases) { item in
                Text(item.title).tag(item)
            }
        }
    }

    @ViewBuilder
    private var searchButton: some View {
        if scope == .normal {
            Button("多源搜索带入资料", systemImage: "magnifyingglass") { showSearch = true }
                .buttonStyle(.glass)
        }
    }

    private var yearBinding: Binding<String> {
        Binding(
            get: { draft.year.map(String.init) ?? "" },
            set: { (value: String) in draft.year = Int(value) }
        )
    }

    private var coverRow: some View {
        HStack(spacing: 16) {
            coverPreview
            coverButtons
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        if let coverJPEG, let image = UIImage(data: coverJPEG) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: 78, height: 110)
        } else {
            MediaCover(record: draft, width: 78, height: 110)
        }
    }

    private var coverButtons: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhotosPicker("从相册选择封面", selection: $photoItem, matching: .images)
                .buttonStyle(.glass)
            removeCoverButton
        }
    }

    @ViewBuilder
    private var removeCoverButton: some View {
        if draft.coverName != nil || coverJPEG != nil {
            Button("移除封面", role: .destructive) {
                draft.coverName = nil
                coverJPEG = nil
            }
            .buttonStyle(.glass)
        }
    }

    private var recordSection: some View {
        Section("我的记录") {
            statusPicker
            ratingRow
            optionalDate("开始日期", date: $draft.startDate)
            optionalDate("看完日期", date: $draft.finishDate)
            progressRow
            Stepper("重看 \(draft.rewatchCount) 次", value: $draft.rewatchCount, in: 0...999)
            TextField("标签，用逗号分隔", text: tags)
            validationHint
        }
    }

    private var statusPicker: some View {
        Picker("状态", selection: $draft.status) {
            ForEach(MediaStatus.allCases) { item in
                Text(item.title).tag(item)
            }
        }
        .onChange(of: draft.status) { _, new in
            handleStatusChange(new)
        }
    }

    private func handleStatusChange(_ new: MediaStatus) {
        if new == .active && draft.startDate == nil {
            draft.startDate = Calendar.current.startOfDay(for: Date())
        }
        if new == .finished && draft.finishDate == nil {
            draft.finishDate = Calendar.current.startOfDay(for: Date())
        }
    }

    private var ratingRow: some View {
        HStack {
            Text("我的评分")
            Spacer()
            ForEach(1...5, id: \.self) { score in
                starButton(score)
            }
        }
    }

    private func starButton(_ score: Int) -> some View {
        Button {
            draft.rating = draft.rating == score ? 0 : score
        } label: {
            Image(systemName: draft.rating >= score ? "star.fill" : "star")
                .foregroundStyle(.blue)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(score) 星")
    }

    private var progressRow: some View {
        HStack {
            Text("进度（\(draft.kind.progressUnit)）")
            TextField("当前", value: $draft.progress, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
            Text("/")
            TextField("总数（0 未知）", value: $draft.totalProgress, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder
    private var validationHint: some View {
        if !draft.isValid {
            Text("请填标题；评分 0–5，进度不能超过总数；看完日期不能早于开始日期。总数 0 表示未知。")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var reviewSection: some View {
        Section("短评") {
            TextEditor(text: $draft.review).frame(minHeight: 100)
        }
    }

    private var quotesSection: some View {
        Section("摘抄金句") {
            TextEditor(text: $draft.quotes).frame(minHeight: 100)
        }
    }

    private var externalSection: some View {
        Section("外部资料") {
            TextField("外部评分（保留来源和满分制）", text: $draft.externalRating)
            TextEditor(text: $draft.synopsis).frame(minHeight: 100)
            ForEach(draft.credits, id: \.self) { credit in
                creditRow(credit)
            }
        }
    }

    private func creditRow(_ credit: MediaCredit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            creditLink(credit)
            Text(credit.notice).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func creditLink(_ credit: MediaCredit) -> some View {
        if let url = MediaCatalog.secureURL(credit.url) {
            Link(credit.source, destination: url)
        }
    }

    private var actionsSection: some View {
        Section {
            if busy { ProgressView() }
            shareButtons
            Button(transferActionTitle) { showTransfer = true }
                .buttonStyle(.glass)
        }
        .disabled(!draft.isValid || busy)
    }

    private var transferActionTitle: String {
        scope == .normal ? "转入私密" : "转回书影"
    }

    @ViewBuilder
    private var shareButtons: some View {
        if scope == .privateNote {
            Button("分享 / 导出私密书影") { privateShare = true }
                .buttonStyle(.glass)
        } else {
            Button("生成分享卡") { makeCard() }
                .buttonStyle(.glass)
            Button("导出 Markdown / 文本") { exportText() }
                .buttonStyle(.glass)
            Button("分享纯文本") { if save(close: false) { shareText = true } }
                .buttonStyle(.glass)
        }
    }

    private func optionalDate(_ title: String, date: Binding<Date?>) -> some View {
        let toggleBinding: Binding<Bool> = Binding(
            get: { date.wrappedValue != nil },
            set: { (enabled: Bool) in
                date.wrappedValue = enabled ? Calendar.current.startOfDay(for: Date()) : nil
            }
        )
        let dateBinding: Binding<Date> = Binding(
            get: { date.wrappedValue ?? Date() },
            set: { (value: Date) in date.wrappedValue = value }
        )
        return VStack(alignment: .leading) {
            Toggle(title, isOn: toggleBinding)
            if date.wrappedValue != nil {
                DatePicker(title, selection: dateBinding, displayedComponents: .date)
                    .labelsHidden()
            }
        }
    }

    @discardableResult
    private func save(close: Bool) -> Bool {
        do {
            try store.saveMediaRecord(draft, coverJPEG: coverJPEG, scope: scope)
            if let saved = store.mediaRecord(id: draft.id, scope: scope) {
                draft = saved
                original = saved
            }
            coverJPEG = nil
            if close { dismiss() }
            return true
        } catch {
            message = "保存未完成：\(error.localizedDescription)"
            return false
        }
    }

    private func transfer() {
        guard save(close: false) else { return }
        do {
            if scope == .normal {
                try store.transferMediaToPrivate(id: draft.id)
            } else if let error = store.transferToNormal(id: draft.id) {
                throw CatalogError.message(error)
            }
            dismiss()
        } catch {
            message = "转移未完成：\(error.localizedDescription)"
        }
    }

    private func makeCard() {
        guard save(close: false) else { return }
        busy = true
        let record: MediaRecord = draft
        Task {
            let cover: UIImage? = await MediaShare.cover(for: record, store: store)
            guard scope == .normal || store.isPrivateUnlocked else { busy = false; return }
            let card = MediaRecordShareCard(record: record, cover: cover)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 2
            if let image = renderer.uiImage {
                shareImage = ShareImageItem(image: image)
            } else {
                message = "分享卡生成失败"
            }
            busy = false
        }
    }

    private func exportText() {
        guard save(close: false) else { return }
        do {
            let url: URL = try MediaShare.export(draft, store: store)
            shareFile = ShareFileItem(url: url)
        } catch {
            message = error.localizedDescription
        }
    }
}
