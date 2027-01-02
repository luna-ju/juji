import SwiftUI

struct CatalogSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("media.catalogSources") private var selected = ""
    @State private var keys: [CatalogSource: String] = [:]
    @State private var message: String?
    private let keyed: [CatalogSource] = [.googleBooks, .tmdb, .trakt, .myAnimeList]
    var body: some View {
        Form {
            Section {
                Text("只有点搜索或选择资料时联网。搜索词会发送给勾选的来源；不会上传笔记、短评或私密内容。封面保存到本机后不再在线加载。")
                    .font(.subheadline)
                Text("以下均为未验证的候选适配器，默认关闭。开发环境九源探测均未取得 HTTP 响应；启用后可自行试用，以逐源结果为准。来源授权条款尚待核对，公开发布前须完成审查。失败可手填。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("搜索来源") {
                ForEach(CatalogSource.allCases) { source in
                    Toggle(source.title + (source.needsKey ? "（需配置）" : ""), isOn: enabled(source))
                }
            }
            Section("API 配置（仅存本机钥匙串，不入备份）") {
                ForEach(keyed) { source in
                    VStack(alignment: .leading) {
                        Text(source.title).font(.headline)
                        SecureField(keyLabel(source), text: Binding(get: { keys[source] ?? "" }, set: { keys[source] = $0 }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    }
                }
                Button("保存 API 配置") {
                    do {
                        for source in keyed { try CatalogKeyStore.write(keys[source] ?? "", source: source) }
                        message = "API 配置已保存。连接是否可用请返回搜索验证。"
                    } catch { message = error.localizedDescription }
                }.buttonStyle(.glass)
                Text("TMDB 填 API Read Access Token（Bearer）；Trakt 和 MAL 填开发者 Client ID；Google Books API key 可选。不需要登录这些服务的个人账号，也不保存账号密码。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("来源说明") {
                ForEach(CatalogSource.allCases) { source in
                    Text(source.credit).font(.caption).foregroundStyle(.secondary)
                }
                Text("豆瓣：未采用无授权旧接口或网页抓取。可在豆瓣网站查资料，把链接与评分手动记录；不尝试绕过验证码或反爬。")
                    .font(.caption)
                Link("打开豆瓣", destination: URL(string: "https://www.douban.com")!)
            }
            if let message { Section { Text(message).foregroundStyle(.secondary) } }
        }
        .navigationTitle("书影数据源")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        .onAppear { for source in keyed { keys[source] = CatalogKeyStore.read(source) } }
        .onDisappear { keys = [:] }
    }

    private func keyLabel(_ source: CatalogSource) -> String {
        source == .tmdb ? "API Read Access Token" : source == .googleBooks ? "API key（可选）" : "Client ID"
    }
    private func enabled(_ source: CatalogSource) -> Binding<Bool> {
        Binding(get: { selected.split(separator: ",").contains(Substring(source.rawValue)) }, set: { enabled in
            var values = Set(selected.split(separator: ",").map(String.init))
            if enabled { values.insert(source.rawValue) } else { values.remove(source.rawValue) }
            selected = values.sorted().joined(separator: ",")
        })
    }
}

struct CatalogSearchView: View {
    @Environment(\.dismiss) private var dismiss
    let kind: MediaKind
    let onChoose: (CatalogHit, Data?, String?) -> Void
    @AppStorage("media.catalogSources") private var selected = ""
    @State private var query = ""
    @State private var reports: [CatalogReport] = []
    @State private var searching = false
    @State private var importing = false
    @State private var task: Task<Void, Never>?
    @State private var showSettings = false
    @State private var requestID = UUID()

    private var groups: [CatalogGroup] { MediaCatalog.merged(reports.flatMap(\.hits)) }

    var body: some View {
        List {
            Section {
                TextField("输入\(kind.title)的标题", text: $query).submitLabel(.search).onSubmit(search)
                HStack {
                    Button(searching ? "取消搜索" : "多源并行搜索") {
                        if searching { task?.cancel(); searching = false; requestID = UUID() } else { search() }
                    }.buttonStyle(.glass).disabled(importing || query.trimmingCharacters(in: .whitespaces).isEmpty)
                    Spacer()
                    Button("数据源") { showSettings = true }.buttonStyle(.glass)
                }
                Text("仅发送标题关键词。无账号登录；来源可能限流或需 API 钥匙。搜索失败可直接返回手填。")
                    .font(.caption).foregroundStyle(.secondary)
                if selected.isEmpty { Text("尚未启用数据源。可在“数据源”中启用未验证的候选来源，或返回手填。").font(.caption).foregroundStyle(.secondary) }
            }
            if searching || importing { Section { ProgressView(importing ? "带入资料并缓存封面…" : "正在查询各来源…") } }
            if !reports.isEmpty {
                Section("逐源结果") {
                    ForEach(reports) { report in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(report.source.title).font(.subheadline.weight(.medium))
                            Text(report.message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("搜索结果 · 同名同年合并，展开选择来源") {
                ForEach(groups) { group in
                    DisclosureGroup {
                        ForEach(group.alternatives) { hit in
                            Button { choose(hit) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("带入 \(hit.source.title) 的资料").foregroundStyle(.blue)
                                    Text(hit.record.creator).font(.caption).foregroundStyle(.secondary)
                                    Text(hit.record.externalRating).font(.caption).foregroundStyle(.secondary)
                                    Text(hit.record.synopsis).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                }.padding(.vertical, 5)
                            }.disabled(importing)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.alternatives[0].record.title).font(.headline)
                            Text("\(group.alternatives[0].record.year.map(String.init) ?? "年份未知") · \(group.alternatives.map { $0.source.title }.joined(separator: " / "))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !searching && groups.isEmpty { Text("暂无结果，可切换数据源重试或返回手动填写。") .foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("搜索书影资料")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回手填") { dismiss() } } }
        .sheet(isPresented: $showSettings) { NavigationStack { CatalogSettingsView() } }
        .onDisappear { task?.cancel(); requestID = UUID() }
    }

    private func search() {
        task?.cancel()
        let id = UUID(); requestID = id
        let sources = Set(selected.split(separator: ",").compactMap { CatalogSource(rawValue: String($0)) })
        searching = true; reports = []
        let query = query
        task = Task {
            let results = await MediaCatalog.search(query, kind: kind, sources: sources)
            guard !Task.isCancelled, requestID == id else { return }
            reports = results; searching = false
        }
    }

    private func choose(_ hit: CatalogHit) {
        task?.cancel(); importing = true
        task = Task {
            var selected = hit
            var notices: [String] = []
            do { selected = try await MediaCatalog.enriched(hit) }
            catch { notices.append("额外资料未带入：\(error.localizedDescription)") }
            guard !Task.isCancelled else { return }
            var prepared: Data?
            if let cover = selected.coverURL {
                do {
                    let data = try await MediaCatalog.coverData(cover)
                    prepared = await Task.detached(priority: .userInitiated) { NoteStore.prepareImageData(data) }.value
                    if prepared == nil { notices.append("封面无法解码，请从相册选图。") }
                } catch { notices.append("封面未缓存，可从相册选择：\(error.localizedDescription)") }
            }
            guard !Task.isCancelled else { return }
            importing = false
            onChoose(selected, prepared, notices.isEmpty ? nil : notices.joined(separator: "\n"))
        }
    }
}
