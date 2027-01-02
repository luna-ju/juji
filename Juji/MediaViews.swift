import SwiftUI
import PhotosUI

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

    private var records: [MediaRecord] {
        store.mediaRecords.filter {
            (kind == nil || $0.kind == kind) && (status == nil || $0.status == status)
                && (year == nil || $0.year == year)
                && (query.isEmpty || $0.title.localizedStandardContains(query) || $0.creator.localizedStandardContains(query))
        }.sorted { a, b in
            if sortByRating && a.rating != b.rating { return a.rating > b.rating }
            if a.finishDate != b.finishDate { return (a.finishDate ?? .distantPast) > (b.finishDate ?? .distantPast) }
            return a.updatedAt > b.updatedAt
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    filters
                    if let error = store.mediaLoadError {
                        Text(error).foregroundStyle(.red)
                    } else if records.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "记下看过的世界" : "没有找到记录",
                                               systemImage: "books.vertical", description: Text("点 + 手动记录，或搜索资料带入。封面保存后离线可看。"))
                    } else if grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 14)], spacing: 20) {
                            ForEach(records) { record in
                                NavigationLink { MediaEditorView(record: record) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        MediaCover(record: record, width: 100, height: 142)
                                        Text(record.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                        Text("\(record.stars) · \(record.status.title)").font(.caption2).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                                }.buttonStyle(.plain)
                                .contextMenu { Button("删除记录", role: .destructive) { deleteRecord = record } }
                            }
                        }
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(records) { record in
                                NavigationLink { MediaEditorView(record: record) } label: { MediaRow(record: record) }
                                    .buttonStyle(.plain)
                                    .contextMenu { Button("删除记录", role: .destructive) { deleteRecord = record } }
                            }
                        }
                    }
                }.padding(16).padding(.bottom, 90)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("书影")
            .tabTitleDisplayMode()
            .searchable(text: $query, prompt: "标题或作者 / 导演")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle("封面墙", isOn: $grid)
                        Toggle("优先按我的评分排序", isOn: $sortByRating)
                        Toggle("看完自动生成日记", isOn: Binding(get: { store.mediaLibrary.autoDiary }, set: {
                            do { try store.setMediaAutoDiary($0) } catch { message = error.localizedDescription }
                        }))
                        Button("数据源与 API 配置") { showSources = true }
                        NavigationLink("书影统计与分享") { MediaStatisticsView() }
                    } label: { Image(systemName: "ellipsis") }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button { newRecord = MediaRecord() } label: {
                    Image(systemName: "plus").font(.system(size: 22, weight: .semibold)).frame(width: 42, height: 42)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).tint(.blue)
                .accessibilityLabel("新增书影").padding(.trailing, 20).padding(.bottom, 16)
                .disabled(store.mediaLoadError != nil)
            }
            .sheet(item: $newRecord) { record in NavigationStack { MediaEditorView(record: record) } }
            .sheet(isPresented: $showSources) { NavigationStack { CatalogSettingsView() } }
            .alert("删除书影？", isPresented: Binding(get: { deleteRecord != nil }, set: { if !$0 { deleteRecord = nil } })) {
                Button("取消", role: .cancel) { deleteRecord = nil }
                Button("删除", role: .destructive) {
                    if let record = deleteRecord {
                        do { try store.deleteMediaRecord(id: record.id) } catch { message = error.localizedDescription }
                    }
                    deleteRecord = nil
                }
            } message: { Text("书影记录会删除，已生成的看完笔记保留。") }
            .alert("操作提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("知道了", role: .cancel) { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private var filters: some View {
        HStack {
            Menu {
                Button("全部类型") { kind = nil }
                ForEach(MediaKind.allCases) { item in Button(item.title) { kind = item } }
            } label: { Text(kind?.title ?? "类型") }.buttonStyle(.glass)
            Menu {
                Button("全部状态") { status = nil }
                ForEach(MediaStatus.allCases) { item in Button(item.title) { status = item } }
            } label: { Text(status?.title ?? "状态") }.buttonStyle(.glass)
            Menu {
                Button("全部发行年份") { year = nil }
                ForEach(Array(Set(store.mediaRecords.compactMap(\.year))).sorted(by: >), id: \.self) { value in
                    Button(String(value)) { year = value }
                }
            } label: { Text(year.map(String.init) ?? "年份") }.buttonStyle(.glass)
            Spacer(minLength: 0)
        }
    }
}

struct MediaCover: View {
    @EnvironmentObject private var store: NoteStore
    let record: MediaRecord
    var width: CGFloat = 68
    var height: CGFloat = 96
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color.blue.opacity(0.06))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: record.kind.symbol).font(.title2).foregroundStyle(.blue.opacity(0.5)) }
        }
        .frame(width: width, height: height).clipped().clipShape(.rect(cornerRadius: 10))
        .task(id: "\(record.id)/\(record.coverName ?? "")/\(store.isPrivateUnlocked)") {
            image = nil
            guard let name = record.coverName, store.canReadImage(noteID: record.id) else { return }
            let url = store.imageURL(noteID: record.id, name: name)
            let key = "\(record.id.uuidString)/\(name)"
            let allowCache = store.mediaRecord(id: record.id) != nil
            let loaded = await Task.detached(priority: .userInitiated) {
                ThumbnailCache.shared.thumbnail(url: url, key: key, maxPixel: max(width, height) * 3, cacheAllowed: allowCache)
            }.value
            guard !Task.isCancelled, store.canReadImage(noteID: record.id) else { return }
            image = loaded
        }
        .onChange(of: store.isPrivateUnlocked) { _, unlocked in
            if !unlocked && store.mediaRecord(id: record.id) == nil { image = nil }
        }
    }
}

private struct MediaRow: View {
    let record: MediaRecord
    var body: some View {
        HStack(spacing: 14) {
            MediaCover(record: record)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.title).font(.headline).lineLimit(2)
                Text(record.creator).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text("\(record.kind.title) · \(record.status.title) · \(record.stars)").font(.caption).foregroundStyle(.blue)
                if let date = record.finishDate { Text(date, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }.padding(12).noteSurface()
    }
}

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
        self.scope = scope; _draft = State(initialValue: record); _original = State(initialValue: record)
    }

    private var tags: Binding<String> {
        Binding(get: { draft.tags.joined(separator: "，") }, set: {
            draft.tags = Array(Set($0.components(separatedBy: CharacterSet(charactersIn: ",，、")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
        })
    }

    var body: some View {
        Group {
            if scope == .privateNote && !store.isPrivateUnlocked { ContentUnavailableView("私密已锁定", systemImage: "lock") }
            else { form }
        }
        .navigationTitle(draft.title.isEmpty ? "新增书影" : draft.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(draft != original || coverJPEG != nil)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") {
                    if draft != original || coverJPEG != nil { showDiscard = true } else { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save(close: true) }.disabled(!draft.isValid || busy)
            }
        }
        .interactiveDismissDisabled(draft != original || coverJPEG != nil)
        .sheet(isPresented: $showSearch) {
            NavigationStack {
                CatalogSearchView(kind: draft.kind) { hit, imageData, notice in
                    let existing = draft
                    draft.kind = hit.record.kind; draft.title = hit.record.title; draft.creator = hit.record.creator
                    draft.year = hit.record.year; draft.externalRating = hit.record.externalRating
                    draft.synopsis = hit.record.synopsis; draft.sourceURL = hit.record.sourceURL
                    draft.credits = hit.record.credits; draft.platform = hit.record.platform
                    draft.totalProgress = hit.record.totalProgress; draft.tags = Array(Set(existing.tags + hit.record.tags)).sorted()
                    if let imageData { coverJPEG = imageData }
                    showSearch = false
                    if let notice { message = notice }
                }
            }
        }
        .sheet(item: $shareImage) { item in StatsSharePreviewView(image: item.image) }
        .sheet(item: $shareFile) { item in ShareSheet(items: [item.url]) }
        .sheet(isPresented: $shareText) { ShareSheet(items: [draft.markdown()]) }
        .alert("操作提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("知道了", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .confirmationDialog(scope == .normal ? "转入私密？" : "转回书影？", isPresented: $showTransfer, titleVisibility: .visible) {
            Button(scope == .normal ? "保存并转入私密" : "保存并转回书影") { transfer() }
        } message: {
            Text(scope == .normal ? "记录与封面将加密；关联的自动看完笔记也会转私密。普通备份和书影统计不再包含该记录。" : "转回后会出现在书影页并参与书影统计。已转私密的关联笔记继续保留在私密。")
        }
        .confirmationDialog("分享私密书影？", isPresented: $privateShare, titleVisibility: .visible) {
            Button("生成明文分享卡") { makeCard() }
            Button("导出明文 Markdown") { exportText() }
            Button("分享明文文本") { if save(close: false) { shareText = true } }
        } message: { Text("分享内容将以明文离开私密区，封面、标题、评分与短评可能被接收方保留。") }
        .onChange(of: store.isPrivateUnlocked) { _, unlocked in
            if scope == .privateNote && !unlocked {
                draft = MediaRecord(); original = draft; coverJPEG = nil; shareImage = nil; shareFile = nil; shareText = false
                showSearch = false; showTransfer = false; privateShare = false; photoItem = nil
                dismiss()
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                busy = true
                defer { busy = false; photoItem = nil }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw CatalogError.message("未能读取相册封面") }
                    let prepared = await Task.detached(priority: .userInitiated) { NoteStore.prepareImageData(data) }.value
                    guard scope == .normal || store.isPrivateUnlocked else { return }
                    guard let prepared else { throw CatalogError.message("封面格式不支持") }
                    coverJPEG = prepared
                } catch { message = error.localizedDescription }
            }
        }
    }

    private var form: some View {
        Form {
            Section("资料") {
                Picker("类型", selection: $draft.kind) { ForEach(MediaKind.allCases) { Text($0.title).tag($0) } }
                if scope == .normal {
                    Button("多源搜索带入资料", systemImage: "magnifyingglass") { showSearch = true }.buttonStyle(.glass)
                }
                HStack(spacing: 16) {
                    if let coverJPEG, let image = UIImage(data: coverJPEG) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 78, height: 110)
                    } else { MediaCover(record: draft, width: 78, height: 110) }
                    VStack(alignment: .leading, spacing: 12) {
                        PhotosPicker("从相册选择封面", selection: $photoItem, matching: .images).buttonStyle(.glass)
                        if draft.coverName != nil || coverJPEG != nil {
                            Button("移除封面", role: .destructive) { draft.coverName = nil; coverJPEG = nil }.buttonStyle(.glass)
                        }
                    }
                }
                TextField("标题（必填）", text: $draft.title).accessibilityIdentifier("mediaTitle")
                TextField("作者 / 导演", text: $draft.creator)
                TextField("发行年份", text: Binding(get: { draft.year.map(String.init) ?? "" }, set: { draft.year = Int($0) })).keyboardType(.numberPad)
                TextField("平台来源", text: $draft.platform)
                TextField("来源链接", text: $draft.sourceURL).keyboardType(.URL).textInputAutocapitalization(.never)
            }
            Section("我的记录") {
                Picker("状态", selection: $draft.status) { ForEach(MediaStatus.allCases) { Text($0.title).tag($0) } }
                    .onChange(of: draft.status) { _, new in
                        if new == .active && draft.startDate == nil { draft.startDate = Calendar.current.startOfDay(for: Date()) }
                        if new == .finished && draft.finishDate == nil { draft.finishDate = Calendar.current.startOfDay(for: Date()) }
                    }
                HStack {
                    Text("我的评分")
                    Spacer()
                    ForEach(1...5, id: \.self) { score in
                        Button { draft.rating = draft.rating == score ? 0 : score } label: {
                            Image(systemName: draft.rating >= score ? "star.fill" : "star").foregroundStyle(.blue)
                        }.buttonStyle(.plain).accessibilityLabel("\(score) 星")
                    }
                }
                optionalDate("开始日期", date: $draft.startDate)
                optionalDate("看完日期", date: $draft.finishDate)
                HStack {
                    Text("进度（\(draft.kind.progressUnit)）")
                    TextField("当前", value: $draft.progress, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    Text("/")
                    TextField("总数（0 未知）", value: $draft.totalProgress, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
                Stepper("重看 \(draft.rewatchCount) 次", value: $draft.rewatchCount, in: 0...999)
                TextField("标签，用逗号分隔", text: tags)
                if !draft.isValid { Text("请填标题；评分 0–5，进度不能超过总数；看完日期不能早于开始日期。总数 0 表示未知。") .font(.caption).foregroundStyle(.red) }
            }
            Section("短评") { TextEditor(text: $draft.review).frame(minHeight: 100) }
            Section("摘抄金句") { TextEditor(text: $draft.quotes).frame(minHeight: 100) }
            Section("外部资料") {
                TextField("外部评分（保留来源和满分制）", text: $draft.externalRating)
                TextEditor(text: $draft.synopsis).frame(minHeight: 100)
                ForEach(draft.credits, id: \.self) { credit in
                    VStack(alignment: .leading, spacing: 4) {
                        if let url = MediaCatalog.secureURL(credit.url) { Link(credit.source, destination: url) }
                        Text(credit.notice).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if busy { ProgressView() }
                if scope == .privateNote {
                    Button("分享 / 导出私密书影") { privateShare = true }.buttonStyle(.glass)
                } else {
                    Button("生成分享卡") { makeCard() }.buttonStyle(.glass)
                    Button("导出 Markdown / 文本") { exportText() }.buttonStyle(.glass)
                    Button("分享纯文本") { if save(close: false) { shareText = true } }.buttonStyle(.glass)
                }
                Button(scope == .normal ? "转入私密" : "转回书影") { showTransfer = true }.buttonStyle(.glass)
            }.disabled(!draft.isValid || busy)
        }
    }

    private func optionalDate(_ title: String, date: Binding<Date?>) -> some View {
        VStack(alignment: .leading) {
            Toggle(title, isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Calendar.current.startOfDay(for: Date()) : nil }))
            if date.wrappedValue != nil {
                DatePicker(title, selection: Binding(get: { date.wrappedValue ?? Date() }, set: { date.wrappedValue = $0 }), displayedComponents: .date)
                    .labelsHidden()
            }
        }
    }

    @discardableResult private func save(close: Bool) -> Bool {
        do {
            try store.saveMediaRecord(draft, coverJPEG: coverJPEG, scope: scope)
            if let saved = store.mediaRecord(id: draft.id, scope: scope) { draft = saved; original = saved }
            coverJPEG = nil
            if close { dismiss() }
            return true
        } catch { message = "保存未完成：\(error.localizedDescription)"; return false }
    }

    private func transfer() {
        guard save(close: false) else { return }
        do {
            if scope == .normal { try store.transferMediaToPrivate(id: draft.id) }
            else if let error = store.transferToNormal(id: draft.id) { throw CatalogError.message(error) }
            dismiss()
        } catch { message = "转移未完成：\(error.localizedDescription)" }
    }

    private func makeCard() {
        guard save(close: false) else { return }
        busy = true
        let record = draft
        Task {
            let cover = await MediaShare.cover(for: record, store: store)
            guard scope == .normal || store.isPrivateUnlocked else { busy = false; return }
            let renderer = ImageRenderer(content: MediaRecordShareCard(record: record, cover: cover).environment(\.colorScheme, .light))
            renderer.scale = 2
            if let image = renderer.uiImage { shareImage = ShareImageItem(image: image) }
            else { message = "分享卡生成失败" }
            busy = false
        }
    }

    private func exportText() {
        guard save(close: false) else { return }
        do { shareFile = ShareFileItem(url: try MediaShare.export(draft, store: store)) }
        catch { message = error.localizedDescription }
    }
}
