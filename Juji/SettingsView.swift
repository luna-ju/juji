import SwiftUI
import PhotosUI

/// 设置页（M3）：资料卡（可编辑）+ 四项数据卡 + 统计入口 + 外观 +
/// 导出 Markdown + 数据备份/恢复 + 私密说明 + 恢复状态反馈。
struct SettingsView: View {
    @EnvironmentObject private var store: NoteStore

    @AppStorage("profile.name") private var profileName = "小橘"
    @AppStorage("profile.signature") private var profileSignature = "随手记点什么"
    @AppStorage("app.appearance") private var appearance = "system"


    @State private var avatarImage: UIImage?
    @State private var avatarPickerItem: PhotosPickerItem?
    @State private var showProfileEdit = false
    @State private var draftName = ""
    @State private var draftSignature = ""

    @State private var totalWordText = "计算中"
    @State private var shareFile: ShareFileItem?
    @State private var showBackupOptions = false
    @State private var restoreRequest = 0
    @State private var restoreEvents: [String] = []
    @State private var restoreStatus = ""
    @State private var restoreBusy = false
    @State private var restoreCandidate: RestoreCandidate?

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "橘记 \(version)（\(build)）· 本地记录"
    }


    private var lastBackupText: String {
        let t = UserDefaults.standard.double(forKey: "backup.lastAt")
        guard t > 0 else { return "还没有备份过，建议现在备一份" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return "上次备份 \(f.string(from: Date(timeIntervalSince1970: t)))"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 顶部对齐笔记页胶囊行高度：外层 padding 16 + 本占位 22
                    // + VStack 间距 16 = 54，与胶囊行等高，切 tab 不上下窜
                    Color.clear.frame(height: 22).accessibilityHidden(true)
                    profileCard
                    dataCards
                    statsEntry
                    appearanceCard
                    exportCard
                    backupCard
                    storageCard
                    privateInfoCard
                    NavigationLink { CatalogSettingsView() } label: {
                        rowLabel(icon: "books.vertical", title: "书影数据源", subtitle: "来源开关与本机 API 配置")
                    }.buttonStyle(.plain)
                    Text("独立实现 · 风格参考 Coda（Wow-CaiCai/Coda），未采用其代码或素材。")
                        .font(.caption2).foregroundStyle(.tertiary)
                    Text(versionText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("设置")
            .tabTitleDisplayMode()
            .background {
                BackupPickerPresenter(request: restoreRequest, onPick: { url, name in
                    prepareRestore(from: url, name: name)
                }, onStatus: { restoreStatus = $0 }, onEvent: { event in
                    restoreEvents.append(event)
                    if restoreEvents.count > 24 { restoreEvents.removeFirst() }
                })
                .frame(width: 0, height: 0)
            }
            .sheet(item: $restoreCandidate) { candidate in
                NavigationStack {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(candidate.name).font(.headline)
                        if let error = candidate.errorMessage {
                            Text(error).foregroundStyle(.red)
                            Text("现有数据未改动。")
                        } else {
                            Text(candidate.includesPrivate
                                 ? "将覆盖普通笔记、统计及现有私密正文和图片。私密需备份原设备的密钥才能打开，换机可能无法解密。"
                                 : "将覆盖普通笔记、图片和统计；现有私密笔记及图片会保留。")
                            Button("覆盖恢复", role: .destructive) {
                                performRestore(candidate.url)
                                restoreCandidate = nil
                            }.buttonStyle(.glassProminent)
                        }
                        Spacer()
                    }
                    .padding(24)
                    .navigationTitle(candidate.errorMessage == nil ? "从备份恢复？" : "无法恢复")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(candidate.errorMessage == nil ? "取消" : "关闭") {
                                if candidate.errorMessage == nil { restoreStatus = "已取消恢复，现有数据未改动。" }
                                restoreCandidate = nil
                            }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .onDisappear {
                    try? FileManager.default.removeItem(at: candidate.url)
                    if restoreStatus.hasPrefix("已选中") {
                        restoreStatus = "已取消恢复，现有数据未改动。"
                    }
                }
            }
            .onAppear { loadAvatar() }
            .task(id: store.notes.map(\.body)) {
                let bodies = store.notes.filter { !$0.isEmptyContent }.map { $0.body }
                let total = await Task.detached(priority: .userInitiated) {
                    bodies.reduce(0) { $0 + $1.filter { !$0.isWhitespace }.count }
                }.value
                guard !Task.isCancelled else { return }
                totalWordText = "\(total)"
            }
            .onChange(of: avatarPickerItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let jpeg = image.jpegData(compressionQuality: 0.85) {
                        let url = store.documentsURL.appendingPathComponent("avatar.jpg")
                        try? jpeg.write(to: url, options: [.atomic])
                        avatarImage = UIImage(data: jpeg)
                    }
                }
            }
            .sheet(item: $shareFile) { item in
                ShareSheet(items: [item.url])
            }
            .alert("编辑资料", isPresented: $showProfileEdit) {
                TextField("昵称", text: $draftName)
                TextField("签名", text: $draftSignature)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let name = draftName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { profileName = name }
                    profileSignature = draftSignature.trimmingCharacters(in: .whitespaces)
                }
            }
            .confirmationDialog("数据备份", isPresented: $showBackupOptions,
                                titleVisibility: .visible) {
                Button("备份（含私密密文）") { makeBackup(includesPrivate: true) }
                Button("备份（不含私密）") { makeBackup(includesPrivate: false) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("含私密的备份只打包加密文件，密钥不进备份：备份丢了也打不开私密，但换机后私密可能解不开。")
            }
        }
    }

    // MARK: - 资料卡 / 数据卡

    private var profileCard: some View {
        HStack(spacing: 14) {
            PhotosPicker(selection: $avatarPickerItem, matching: .images) {
                Group {
                    if let avatarImage {
                        Image(uiImage: avatarImage).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Circle().fill(Color.orange.opacity(0.16))
                            Image(systemName: "person.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(profileName).font(.headline)
                Text(profileSignature.isEmpty ? "随手记点什么" : profileSignature)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                draftName = profileName
                draftSignature = profileSignature
                showProfileEdit = true
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("编辑资料")
        }
        .padding(16)
        .noteSurface(cornerRadius: 20)
    }

    private var dataCards: some View {
        NavigationLink {
            StatsView()
        } label: {
            HStack(spacing: 12) {
                dataCard(title: "笔记数", value: "\(store.visibleNoteCount)")
                dataCard(title: "总字数", value: totalWordText)
                dataCard(title: "记录天数", value: "\(store.recordDayCount)")
                dataCard(title: "待办完成", value: "\(store.doneTodoTotal)")
            }
        }
        .buttonStyle(.plain)
    }

    private func dataCard(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .noteSurface(cornerRadius: 16)
    }

    private var statsEntry: some View {
        NavigationLink {
            StatsView()
        } label: {
            rowLabel(icon: "chart.bar.fill", title: "记录统计",
                     subtitle: "日/周/月/年/全部 · 分享图")
        }
        .buttonStyle(.plain)
    }

    // MARK: - 外观 / 导出 / 备份

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("外观", systemImage: "circle.lefthalf.filled").font(.headline)
            Picker("外观", selection: $appearance) {
                Text("浅灰").tag("light")
                Text("深色").tag("dark")
                Text("跟随系统").tag("system")
            }
            .pickerStyle(.segmented)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteSurface(cornerRadius: 20)
    }

    private var exportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("导出", systemImage: "square.and.arrow.up").font(.headline)
            Text("全部普通笔记导出为 zip（每篇一个 Markdown + 图片文件夹），默认不含私密。单篇导出在笔记长按菜单里。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                if let url = store.exportAllMarkdownZip(scope: .normal) {
                    shareFile = ShareFileItem(url: url)
                } else {
                    NativeAlert.message("导出失败，请重试。")
                }
            } label: {
                Text("导出全部笔记（Markdown）")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteSurface(cornerRadius: 20)
    }

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("数据备份", systemImage: "externaldrive.fill").font(.headline)
            if !restoreStatus.isEmpty {
                Text(restoreStatus).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("restoreStatus")
            }
            if restoreBusy { ProgressView("正在校验备份…") }
            if !restoreEvents.isEmpty {
                DisclosureGroup("恢复诊断与备用方式") {
                    Text("若 App 内选择后没有确认，请到文件 App 长按备份 → 分享 → 橘记；此路线已通过容器验收。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(restoreEvents.joined(separator: "\n")).font(.caption2.monospaced()).textSelection(.enabled)
                }.font(.footnote)
            }
            if let incoming = store.incomingBackupURL {
                Button {
                    prepareRestore(from: incoming, name: incoming.lastPathComponent, needsCopy: true)
                } label: {
                    Text("恢复收到的文件：\(incoming.lastPathComponent)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
                .disabled(restoreBusy)
            }
            Text("\(lastBackupText)。删除 App 或容器数据会丢全部笔记，备份文件请存到文件 App 或发给自己保管。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    showBackupOptions = true
                } label: {
                    Text("备份数据")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.blue)
                        .frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glass)
            .controlSize(.large)
                Button {
                    restoreRequest += 1
                } label: {
                    Text("从备份恢复")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glass)
            .controlSize(.large)
                .disabled(restoreBusy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteSurface(cornerRadius: 20)
    }

    private func rowLabel(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .noteSurface(cornerRadius: 20)
    }

    // MARK: - 存储占用 / 清理（M4）

    @State private var storageText = "计算中"
    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("存储", systemImage: "internaldrive.fill").font(.headline)
            Text("橘记数据占用 \(storageText)（含图片与私密密文）。清理只删不属于任何笔记的孤儿图片；私密未解锁时不清理，避免误删私密图片。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                NativeAlert.message(store.cleanupOrphanImages())
                refreshStorage()
            } label: {
                Text("清理孤儿图片")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteSurface(cornerRadius: 20)
        .onAppear { refreshStorage() }
    }

    private func refreshStorage() {
        let url = store.documentsURL
        Task.detached(priority: .utility) {
            let bytes = NoteStore.directorySize(url)
            let text = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            await MainActor.run { storageText = text }
        }
    }

    // MARK: - 私密说明

    private var privateInfoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("私密笔记", systemImage: "lock.fill")
                .font(.headline)
            Text("私密正文和图片加密存储在本机，面容解锁才能查看，切后台自动锁定。旧版图片在首次解锁或含私密备份前迁移。备份密钥不入包，换机可能打不开；导出默认不含私密。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteSurface(cornerRadius: 20)
    }

    // MARK: - 动作

    private func loadAvatar() {
        let url = store.documentsURL.appendingPathComponent("avatar.jpg")
        avatarImage = UIImage(contentsOfFile: url.path)
    }

    private func makeBackup(includesPrivate: Bool) {
        // 从 confirmationDialog 里触发：等弹窗关闭后再弹分享/提示，
        // 避免呈现时序冲突被吞（点了没反应假象）
        let url = store.makeBackup(includesPrivate: includesPrivate)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if let url {
                shareFile = ShareFileItem(url: url)
            } else {
                NativeAlert.message("备份失败，请重试。")
            }
        }
    }

    private func performRestore(_ url: URL) {
        // 从已校验的确认页提交；结果保留在恢复状态，不依赖全局 alert。
        let message: String
        do {
            message = try store.restoreBackup(from: url)
            loadAvatar()
        } catch {
            message = "恢复失败：\(error.localizedDescription)"
        }
        restoreStatus = message
    }

    private func prepareRestore(from source: URL, name: String, needsCopy: Bool = false) {
        guard !restoreBusy else { return }
        restoreBusy = true
        restoreStatus = "正在读取并校验「\(name)」…"
        Task {
            var ownedURL: URL? = needsCopy ? nil : source
            do {
                let local: URL
                if needsCopy {
                    local = try await Task.detached(priority: .userInitiated) { try BackupImport.copyToTemporary(source) }.value
                } else { local = source }
                ownedURL = local
                let includesPrivate = try await Task.detached(priority: .userInitiated) {
                    let entries = try BackupPackage.read(from: local)
                    guard let raw = entries.first(where: { $0.path == "manifest.json" })?.data else {
                        throw ZipArchive.ZipError.corrupt("manifest.json")
                    }
                    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                    return try decoder.decode(BackupManifest.self, from: raw).includesPrivate
                }.value
                restoreCandidate = RestoreCandidate(url: local, name: name, includesPrivate: includesPrivate)
                restoreStatus = "已选中「\(name)」，等待确认。"
            } catch {
                if let ownedURL { try? FileManager.default.removeItem(at: ownedURL) }
                restoreStatus = "备份无效：\(error.localizedDescription)。现有数据未改动。"
                restoreCandidate = RestoreCandidate(url: ownedURL ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                                    name: name, errorMessage: error.localizedDescription)
            }
            restoreBusy = false
        }
    }
}
