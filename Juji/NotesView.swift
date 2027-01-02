import SwiftUI

/// 笔记页筛选：全部 / 置顶 / 日记 / 某个标签。
enum NoteFilter: Equatable {
    case all
    case pinned
    case diary
    case tag(UUID)
}

struct NotesView: View {
    @EnvironmentObject private var store: NoteStore
    @State private var filter: NoteFilter = .all
    @State private var path: [UUID] = []
    @State private var pendingTransferID: UUID?
    @State private var transferError: String?
    @State private var shareFile: ShareFileItem?

    private var filteredNotes: [Note] {
        let base = store.sortedNotes.filter { !$0.isEmptyContent }
        switch filter {
        case .all: return base
        case .pinned: return base.filter { $0.isPinned }
        case .diary: return base.filter { $0.isDiary }
        case .tag(let id): return base.filter { $0.tagIDs.contains(id) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                    filterBar
                    if filteredNotes.isEmpty {
                        emptyState
                    } else {
                        noteList
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .overlay(alignment: .bottomTrailing) {
                addButton
                    .padding(.trailing, 20)
                    .padding(.bottom, 16)
            }
            .navigationTitle("笔记")
            .tabTitleDisplayMode()
            .navigationDestination(for: UUID.self) { id in
                NoteEditorView(noteID: id)
            }
            .sheet(item: $shareFile) { item in
                ShareSheet(items: [item.url])
            }
            .onChange(of: path) { _, newPath in
                // 真正返回列表才清空笔记；切 tab 时 path 非空，不动正在编辑的笔记
                if newPath.isEmpty {
                    store.cleanupEmptyNotes(scope: .normal)
                }
            }
            .alert("转到私密？", isPresented: Binding(
                get: { pendingTransferID != nil },
                set: { if !$0 { pendingTransferID = nil } })) {
                Button("取消", role: .cancel) { pendingTransferID = nil }
                Button("转私密") {
                    if let id = pendingTransferID {
                        transferError = store.transferToPrivate(id: id)
                    }
                    pendingTransferID = nil
                }
            } message: {
                Text("转入后从普通列表消失，加密存储，需面容解锁才能查看。")
            }
            .alert("转入未完成", isPresented: Binding(
                get: { transferError != nil },
                set: { if !$0 { transferError = nil } })) {
                Button("知道了", role: .cancel) { transferError = nil }
            } message: {
                Text(transferError ?? "")
            }
        }
    }

    // MARK: - 标签胶囊

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                capsule(title: "全部", selected: filter == .all) { filter = .all }
                capsule(title: "置顶", selected: filter == .pinned) { filter = .pinned }
                capsule(title: "日记", selected: filter == .diary) { filter = .diary }
                ForEach(store.tags) { tag in
                    capsule(title: tag.name, selected: filter == .tag(tag.id)) {
                        filter = .tag(tag.id)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func capsule(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    if selected {
                        Capsule().fill(Color.blue)
                    } else {
                        Capsule().fill(Color(.secondarySystemGroupedBackground))
                    }
                }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 列表

    private var noteList: some View {
        List {
            ForEach(filteredNotes) { note in
                NoteCardView(note: note)
                    .contentShape(Rectangle())
                    .onTapGesture { path.append(note.id) }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.delete(id: note.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                    .contextMenu {
                        Button {
                            store.togglePin(id: note.id)
                        } label: {
                            Label(note.isPinned ? "取消置顶" : "置顶",
                                  systemImage: note.isPinned ? "pin.slash" : "pin")
                        }
                        Button {
                            pendingTransferID = note.id
                        } label: {
                            Label("转私密", systemImage: "lock")
                        }
                        Button {
                            if let url = store.exportSingleMarkdown(note: note) {
                                shareFile = ShareFileItem(url: url)
                            }
                        } label: {
                            Label("导出 Markdown", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            store.delete(id: note.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .contentMargins(.bottom, 88, for: .scrollContent)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "note.text")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.blue.opacity(0.55))
            Text(emptyMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyMessage: String {
        switch filter {
        case .all: return "还没有笔记\n点右下角 + 随手记点什么"
        case .pinned: return "没有置顶笔记\n长按卡片可以置顶"
        case .diary: return "还没有日记\n编辑笔记时点日历图标标记"
        case .tag: return "这个标签下还没有笔记"
        }
    }

    private var addButton: some View {
        Button {
            guard path.isEmpty else { return }
            let note = store.createNote()
            path.append(note.id)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 42, height: 42)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.blue)
        .accessibilityLabel("新建笔记")
        .accessibilityIdentifier("newNoteButton")
    }
}

// MARK: - 卡片（笔记页与搜索页共用）

struct NoteCardView: View {
    @EnvironmentObject private var store: NoteStore
    let note: Note
    /// 私密卡片不露正文预览与缩略图（规格 §3），只留标题与元信息。
    var showPreview: Bool = true

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if note.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                    Text(note.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                }

                if showPreview && !note.previewText.isEmpty {
                    Text(note.previewText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                metaRow
            }
            Spacer(minLength: 0)
            if showPreview, let first = note.imageNames.first {
                NoteThumbnail(noteID: note.id, name: first, size: 64)
            }
        }
        .padding(14)
        .noteSurface(cornerRadius: 16)
    }

    private var metaRow: some View {
        HStack(spacing: 8) {
            if note.isDiary {
                Label(diaryDateText, systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            if !note.todos.isEmpty {
                Label("\(note.doneTodoCount)/\(note.todos.count)",
                      systemImage: "checklist")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(note.tagIDs, id: \.self) { tagID in
                if let tag = store.tag(id: tagID) {
                    Text(tag.name)
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                }
            }
            Spacer(minLength: 0)
            Text(note.updatedAt, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 2)
    }

    private var diaryDateText: String {
        let date = note.diaryDate ?? note.createdAt
        // 非今年带年份，避免改完日期看不出是哪一年
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day())
        }
        return date.formatted(.dateTime.year().month().day())
    }
}

/// 降采样缩略图，缓存命中直接显示，不阻塞滚动。
struct NoteThumbnail: View {
    @EnvironmentObject private var store: NoteStore
    let noteID: UUID
    let name: String
    var size: CGFloat = 64
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.tertiarySystemGroupedBackground)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: "\(noteID)/\(name)/\(store.isPrivateUnlocked)") {
            image = nil
            guard store.canReadImage(noteID: noteID) else { return }
            let url = store.imageURL(noteID: noteID, name: name)
            let key = "\(noteID.uuidString)/\(name)"
            let maxPixel = size * 3
            let cacheAllowed = store.note(id: noteID) != nil
            let loaded = await Task.detached(priority: .userInitiated) {
                ThumbnailCache.shared.thumbnail(url: url, key: key, maxPixel: maxPixel, cacheAllowed: cacheAllowed)
            }.value
            guard !Task.isCancelled, store.canReadImage(noteID: noteID) else { return }
            image = loaded
        }
        .onChange(of: store.isPrivateUnlocked) { _, unlocked in
            if !unlocked && store.note(id: noteID) == nil { image = nil }
        }
    }
}
