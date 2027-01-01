import SwiftUI
import PhotosUI
import UIKit

/// 编辑页：打开就能写、自动保存无保存键。
/// 链接识别方式（稳妥实现）：正文保持纯文字 TextEditor，下方用 NSDataDetector
/// 检出链接单独列出可点开——不做富文本编辑器，避免光标/选区问题。
struct NoteEditorView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.dismiss) private var dismiss
    let noteID: UUID
    var scope: NoteScope = .normal

    @FocusState private var bodyFocused: Bool
    @FocusState private var newTodoFocused: Bool
    @FocusState private var focusedTodoID: UUID?

    /// 收起键盘：正文、待办输入框焦点一并清掉。
    private func dismissKeyboard() {
        bodyFocused = false
        newTodoFocused = false
        focusedTodoID = nil
    }
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showTagSheet = false
    @State private var showDiarySheet = false
    @State private var draftDiaryDate = Date()
    @State private var showTransferConfirm = false
    @State private var transferError: String?
    @State private var toastMessage: String?
    @State private var fullscreenImage: FullscreenImageItem?
    @State private var newTodoText = ""

    private var note: Note? { store.note(id: noteID, scope: scope) }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { note?.body ?? "" },
            set: { newValue in
                guard var n = note else { return }
                n.body = newValue
                store.update(n, scope: scope)
            })
    }

    var body: some View {
        Group {
            if let note {
                editor(note: note)
            } else {
                missingNoteView
            }
        }
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassCapsule()
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if scope == .privateNote {
                    Label("私密 · \(note?.wordCount ?? 0) 字", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(note?.wordCount ?? 0) 字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if scope == .privateNote {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        copyBody()
                    } label: {
                        Label("复制正文", systemImage: "doc.on.doc")
                    }
                    .disabled(note?.body.isEmpty != false)
                }
            }
        }
        .onAppear {
            if note?.body.isEmpty == true {
                bodyFocused = true
            }
        }
        .onDisappear {
            // 只落盘不清空笔记：切 tab 也会触发 onDisappear，
            // 在这里删空笔记会导致切回来编辑页找不到 note 变白屏。
            // 空笔记清理由列表层在 path 为空（真正返回列表）时做。
            store.flush()
        }
        .alert(scope == .privateNote ? "转回普通笔记？" : "转到私密？",
               isPresented: $showTransferConfirm) {
            Button("取消", role: .cancel) {}
            Button(scope == .privateNote ? "转回普通" : "转私密") {
                performTransfer()
            }
        } message: {
            Text(scope == .privateNote
                 ? "转回后这篇会出现在普通笔记列表，不再加密存储。"
                 : "转入后从普通列表消失，加密存储，需面容解锁才能查看。")
        }
        .alert("操作未完成", isPresented: Binding(
            get: { transferError != nil },
            set: { if !$0 { transferError = nil } })) {
            Button("知道了", role: .cancel) { transferError = nil }
        } message: {
            Text(transferError ?? "")
        }
        .sheet(isPresented: $showTagSheet) {
            TagPickerSheet(noteID: noteID, scope: scope)
                .environmentObject(store)
        }
        .sheet(isPresented: $showDiarySheet) {
            diaryDateSheet
        }
        .fullScreenCover(item: $fullscreenImage) { item in
            FullscreenImageView(noteID: noteID, name: item.name)
                .environmentObject(store)
        }
    }

    private func editor(note: Note) -> some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 日记日期行放正文上方：标记后立刻看得见、点得着。
                    // 此前在正文框（minHeight 220）下方，常被键盘/滚动遮住，
                    // 用户点了「日记」也不知道去哪改日期（0.4.2 反馈无改变）。
                    if note.isDiary {
                        diaryDateRow(note: note)
                    }

                    TextEditor(text: bodyBinding)
                        .accessibilityIdentifier("noteBodyEditor")
                        .focused($bodyFocused)
                        .font(.body)
                        .frame(minHeight: 220)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .noteSurface(cornerRadius: 16)
                        .overlay(alignment: .topLeading) {
                            if note.body.isEmpty {
                                Text(scope == .privateNote ? "私密笔记，加密存储…" : "随手记点什么…")
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 17)
                                    .padding(.vertical, 20)
                                    .allowsHitTesting(false)
                            }
                        }

                    let links = Self.detectLinks(in: note.body)
                    if !links.isEmpty {
                        linksSection(links)
                    }

                    if !note.imageNames.isEmpty {
                        imagesSection(note: note)
                    }

                    todosSection(note: note)

                    if !note.tagIDs.isEmpty {
                        tagsRow(note: note)
                    }

                    // 内容下方空白区：点按收起键盘，不与图片/待办按钮冲突
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .contentShape(Rectangle())
                        .onTapGesture { dismissKeyboard() }
                }
                .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        // 工具条走 safeAreaInset 占位（照橘读选择模式底条写法），
        // 不再以 ZStack 浮层压在底栏玻璃上方，避免切 tab 时两层玻璃叠加闪动。
        .safeAreaInset(edge: .bottom) {
            toolBar(note: note)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }


    /// note 不存在时的兜底（已被转走/删除，或私密已锁定）：不白屏，给返回路。
    private var missingNoteView: some View {
        VStack(spacing: 14) {
                Image(systemName: scope == .privateNote && !store.isPrivateUnlocked
                      ? "lock.fill" : "note.text")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.blue.opacity(0.55))
                Text(scope == .privateNote && !store.isPrivateUnlocked
                     ? "私密已锁定\n返回后用面容解锁查看"
                     : "这篇笔记已不存在\n可能已被转走或删除")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    dismiss()
                } label: {
                    Text("返回列表")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .glassCapsule(interactive: true)
            }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func performTransfer() {
        let error = scope == .privateNote
            ? store.transferToNormal(id: noteID)
            : store.transferToPrivate(id: noteID)
        if let error {
            transferError = error
        } else {
            dismiss()
        }
    }

    private func copyBody() {
        guard let note, !note.body.isEmpty else { return }
        UIPasteboard.general.string = note.body
        showToast("已复制")
    }

    private func showToast(_ message: String) {
        withAnimation { toastMessage = message }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation { toastMessage = nil }
        }
    }

    // MARK: - 链接

    static func detectLinks(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        var urls: [URL] = []
        for match in detector.matches(in: text, range: range) {
            guard let url = match.url, !seen.contains(url.absoluteString) else { continue }
            seen.insert(url.absoluteString)
            urls.append(url)
        }
        return urls
    }

    private func linksSection(_ links: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(links, id: \.absoluteString) { url in
                Link(destination: url) {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .foregroundStyle(.blue)
                        Text(url.absoluteString)
                            .font(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .noteSurface(cornerRadius: 12)
                }
            }
        }
    }

    // MARK: - 图片

    private func imagesSection(note: Note) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
            ForEach(note.imageNames, id: \.self) { name in
                NoteThumbnail(noteID: note.id, name: name, size: 100)
                    .onTapGesture { fullscreenImage = FullscreenImageItem(name: name) }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            removeImage(name: name)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white, .black.opacity(0.45))
                        }
                        .padding(4)
                        .accessibilityLabel("删除图片")
                    }
            }
        }
    }

    private func removeImage(name: String) {
        guard var n = note else { return }
        n.imageNames.removeAll { $0 == name }
        store.update(n, scope: scope)
        store.deleteImage(noteID: noteID, name: name)
    }

    private func importImages(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                guard let current = note, current.imageNames.count < 9 else { break }
                if let data = try? await item.loadTransferable(type: Data.self),
                   let name = await store.importImage(data: data, noteID: noteID),
                   var n = note {
                    n.imageNames.append(name)
                    store.update(n, scope: scope)
                } else {
                    showToast("图片未能加入，请重试")
                }
            }
            pickerItems = []
        }
    }

    // MARK: - 待办（未完成在上，已完成划线沉底）

    private func todosSection(note: Note) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let ordered = note.todos.filter { !$0.isDone } + note.todos.filter { $0.isDone }
            ForEach(ordered) { todo in
                HStack(spacing: 10) {
                    Button {
                        toggleTodo(id: todo.id)
                    } label: {
                        Image(systemName: todo.isDone ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(todo.isDone ? .blue : .secondary)
                    }
                    .buttonStyle(.plain)

                    TextField("待办事项", text: todoTextBinding(id: todo.id))
                        .focused($focusedTodoID, equals: todo.id)
                        .strikethrough(todo.isDone)
                        .foregroundStyle(todo.isDone ? .secondary : .primary)
                        .submitLabel(.done)

                    Button {
                        removeTodo(id: todo.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除待办")
                }
                .padding(.vertical, 6)
            }

            HStack(spacing: 10) {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(.blue)
                TextField("添加待办，回车确认", text: $newTodoText)
                    .focused($newTodoFocused)
                    .submitLabel(.done)
                    .onSubmit { addTodo() }
            }
            .padding(.vertical, 6)
        }
        .padding(14)
        .noteSurface(cornerRadius: 16)
    }

    private func todoTextBinding(id: UUID) -> Binding<String> {
        Binding(
            get: { note?.todos.first { $0.id == id }?.text ?? "" },
            set: { newValue in
                guard var n = note,
                      let idx = n.todos.firstIndex(where: { $0.id == id }) else { return }
                n.todos[idx].text = newValue
                store.update(n, scope: scope)
            })
    }

    private func addTodo() {
        let text = newTodoText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, var n = note else { return }
        n.todos.append(TodoItem(text: text))
        store.update(n, scope: scope)
        newTodoText = ""
    }

    private func toggleTodo(id: UUID) {
        guard var n = note,
              let idx = n.todos.firstIndex(where: { $0.id == id }) else { return }
        n.todos[idx].isDone.toggle()
        n.todos[idx].doneAt = n.todos[idx].isDone ? Date() : nil
        store.update(n, scope: scope)
    }

    private func removeTodo(id: UUID) {
        guard var n = note else { return }
        n.todos.removeAll { $0.id == id }
        store.update(n, scope: scope)
    }

    // MARK: - 标签行

    private func tagsRow(note: Note) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(note.tagIDs, id: \.self) { tagID in
                    if let tag = store.tag(id: tagID) {
                        Text(tag.name)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }
            }
        }
    }

    // MARK: - 工具条（液态玻璃控件层）

    private func toolBar(note: Note) -> some View {
        HStack(spacing: 4) {
            PhotosPicker(selection: $pickerItems, maxSelectionCount: max(1, 9 - note.imageNames.count), matching: .images) {
                toolIcon("photo", label: "插图片")
            }
            .disabled(note.imageNames.count >= 9)
            .onChange(of: pickerItems) { _, items in
                importImages(items)
            }

            Button {
                newTodoFocused = true
            } label: {
                toolIcon("checklist", label: "待办")
            }

            Button {
                showTagSheet = true
            } label: {
                toolIcon("tag", label: "标签")
            }

            Button {
                toggleDiary()
            } label: {
                toolIcon(note.isDiary ? "calendar.badge.checkmark" : "calendar",
                         label: "日记",
                         active: note.isDiary)
            }

            Button {
                store.togglePin(id: noteID, scope: scope)
            } label: {
                toolIcon(note.isPinned ? "pin.fill" : "pin",
                         label: "置顶",
                         active: note.isPinned)
            }

            Button {
                showTransferConfirm = true
            } label: {
                toolIcon(scope == .privateNote ? "lock.open" : "lock",
                         label: scope == .privateNote ? "转普通" : "转私密")
            }

            Button {
                dismissKeyboard()
            } label: {
                toolIcon("chevron.down", label: "收起")
            }
            .accessibilityLabel("收起键盘")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .floatingMaterial(in: Capsule())
    }

    private func toolIcon(_ systemName: String, label: String, active: Bool = false) -> some View {
        VStack(spacing: 2) {
            Image(systemName: systemName)
                .font(.system(size: 18))
            Text(label)
                .font(.caption2)
        }
        .foregroundStyle(active ? .blue : .primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    /// 日记日期行（正文上方）：明确显示当前日期，点开弹窗改。
    /// 用途就是补记以前的日记——把日期改到那一天，卡片按那天显示。
    private func diaryDateRow(note: Note) -> some View {
        Button {
            draftDiaryDate = note.diaryDate ?? note.createdAt
            dismissKeyboard()
            showDiarySheet = true
        } label: {
            HStack(spacing: 8) {
                Label("日记日期：\(diaryDateText(note.diaryDate ?? note.createdAt))",
                      systemImage: "calendar")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.blue)
                Spacer()
                Text("修改")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .noteSurface(cornerRadius: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func diaryDateText(_ date: Date) -> String {
        if Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day())
        }
        return date.formatted(.dateTime.year().month().day())
    }

    /// 选日记日期弹窗：图形日历 + 确认按钮，闭环不靠紧凑 DatePicker
    /// 的小浮窗（容器内可能点不开/改了没确认感）。
    private var diaryDateSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("补记以前的日记就把日期改到那一天，卡片会按这个日期显示。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DatePicker("日记日期", selection: $draftDiaryDate,
                           displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .accessibilityIdentifier("diaryDatePicker")
                Button(role: .destructive) {
                    if var n = note {
                        n.isDiary = false
                        store.update(n, scope: scope)
                    }
                    showDiarySheet = false
                    showToast("已取消日记标记")
                } label: {
                    Text("取消日记标记")
                        .font(.body)
                        .foregroundStyle(.red)
                }
                Spacer()
            }
            .padding(16)
            .navigationTitle("日记日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showDiarySheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        // 立即落盘（setDiaryDate 内 flush），返回卡片立即变
                        store.setDiaryDate(id: noteID, date: draftDiaryDate,
                                           scope: scope)
                        showDiarySheet = false
                        showToast("日记日期已改为 \(diaryDateText(draftDiaryDate))")
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }

    /// 工具条「日记」：未标记则标记并立刻弹选日期（补记流程一步到位）；
    /// 已标记则打开选日期弹窗（取消标记在弹窗里）。
    private func toggleDiary() {
        guard var n = note else { return }
        if !n.isDiary {
            n.isDiary = true
            if n.diaryDate == nil {
                n.diaryDate = n.createdAt
            }
            store.update(n, scope: scope)
        }
        draftDiaryDate = n.diaryDate ?? n.createdAt
        dismissKeyboard()
        showDiarySheet = true
    }
}

struct FullscreenImageItem: Identifiable {
    let name: String
    var id: String { name }
}

/// 点图全屏查看，点任意处关闭。
struct FullscreenImageView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.dismiss) private var dismiss
    let noteID: UUID
    let name: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Text("图片无法读取，请返回后重试").foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task {
            guard store.canReadImage(noteID: noteID) else { dismiss(); return }
            let url = store.imageURL(noteID: noteID, name: name)
            let identity = "\(noteID.uuidString)/\(name)"
            let loaded = await Task.detached(priority: .userInitiated) {
                (try? NoteStore.readImage(at: url, identity: identity)).flatMap { UIImage(data: $0) }
            }.value
            guard !Task.isCancelled, store.canReadImage(noteID: noteID) else { return }
            image = loaded
            failed = loaded == nil
        }
        .onChange(of: store.isPrivateUnlocked) { _, unlocked in
            if !unlocked && store.note(id: noteID) == nil { image = nil; dismiss() }
        }
        .onDisappear { image = nil }
        .onTapGesture { dismiss() }
    }
}

// MARK: - 标签选择 / 新建 / 改名 / 删除

struct TagPickerSheet: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.dismiss) private var dismiss
    let noteID: UUID
    var scope: NoteScope = .normal

    @State private var newTagName = ""
    @State private var renamingTag: Tag?
    @State private var renameText = ""

    private var note: Note? { store.note(id: noteID, scope: scope) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("新建标签", text: $newTagName)
                            .submitLabel(.done)
                            .onSubmit { addTag() }
                        Button("添加") { addTag() }
                            .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("全部标签") {
                    if store.tags.isEmpty {
                        Text("还没有标签，在上面新建一个")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.tags) { tag in
                        Button {
                            toggle(tag: tag)
                        } label: {
                            HStack {
                                Text(tag.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if note?.tagIDs.contains(tag.id) == true {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteTag(id: tag.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .tint(.red)
                            Button {
                                renamingTag = tag
                                renameText = tag.name
                            } label: {
                                Label("改名", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
            .navigationTitle("标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("改名", isPresented: Binding(
                get: { renamingTag != nil },
                set: { if !$0 { renamingTag = nil } })) {
                TextField("标签名", text: $renameText)
                Button("取消", role: .cancel) { renamingTag = nil }
                Button("保存") {
                    if let tag = renamingTag {
                        store.renameTag(id: tag.id, name: renameText)
                    }
                    renamingTag = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addTag() {
        guard let tag = store.createTag(name: newTagName) else { return }
        newTagName = ""
        if note?.tagIDs.contains(tag.id) != true {
            toggle(tag: tag)
        }
    }

    private func toggle(tag: Tag) {
        guard var n = note else { return }
        if n.tagIDs.contains(tag.id) {
            n.tagIDs.removeAll { $0 == tag.id }
        } else {
            n.tagIDs.append(tag.id)
        }
        store.update(n, scope: scope)
    }
}
