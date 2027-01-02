import SwiftUI

enum MediaShare {
    @MainActor static func cover(for record: MediaRecord, store: NoteStore) async -> UIImage? {
        guard let name = record.coverName, store.canReadImage(noteID: record.id) else { return nil }
        let url = store.imageURL(noteID: record.id, name: name)
        let key = "\(record.id.uuidString)/\(name)"
        let image = await Task.detached(priority: .userInitiated) {
            ThumbnailCache.shared.thumbnail(url: url, key: key, maxPixel: 500, cacheAllowed: false)
        }.value
        guard !Task.isCancelled, store.canReadImage(noteID: record.id) else { return nil }
        return image
    }

    @MainActor static func export(_ record: MediaRecord, store: NoteStore) throws -> URL {
        var entries = [ZipArchive.Entry(path: "记录.md", data: Data(record.markdown().utf8))]
        for name in record.imageNames {
            let data = try store.imageData(noteID: record.id, name: name)
            entries.append(.init(path: "images/\(record.id.uuidString)/\(name)", data: data))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("书影记录-\(UUID().uuidString.prefix(8)).zip")
        try ZipArchive.write(entries: entries).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

struct MediaRecordShareCard: View {
    let record: MediaRecord
    let cover: UIImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(record.kind.title + " · 书影记录").font(.subheadline.weight(.medium)).foregroundStyle(.blue)
            HStack(alignment: .top, spacing: 20) {
                shareCover(cover, kind: record.kind, width: 116, height: 166)
                VStack(alignment: .leading, spacing: 12) {
                    Text(record.title).font(.title2.bold()).lineLimit(4)
                    if !record.creator.isEmpty { Text(record.creator).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    Text(record.stars).font(.title3.weight(.semibold)).foregroundStyle(.blue)
                    Text(record.status.title).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !record.review.isEmpty { Text(String(record.review.prefix(800)) + (record.review.count > 800 ? "…（全文见文本导出）" : "")).font(.body).lineSpacing(6).lineLimit(24) }
            if let date = record.finishDate { Text("看完于 " + StatsMath.dayKey(for: date)).font(.caption).foregroundStyle(.secondary) }
            else if let date = record.startDate { Text("开始于 " + StatsMath.dayKey(for: date)).font(.caption).foregroundStyle(.secondary) }
            ForEach(record.credits, id: \.self) { credit in
                Text("资料 / 封面：\(credit.source) · \(credit.url)\n\(credit.notice)").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .padding(28).frame(width: 420, alignment: .leading)
        .foregroundStyle(.black).background(Color(red: 0.96, green: 0.98, blue: 1))
    }
}

@ViewBuilder private func shareCover(_ image: UIImage?, kind: MediaKind, width: CGFloat, height: CGFloat) -> some View {
    ZStack {
        Rectangle().fill(Color.blue.opacity(0.07))
        if let image { Image(uiImage: image).resizable().scaledToFill() }
        else { Image(systemName: kind.symbol).font(.title).foregroundStyle(.blue.opacity(0.5)) }
    }.frame(width: width, height: height).clipped().clipShape(.rect(cornerRadius: 9))
}

struct MediaStatisticsView: View {
    @EnvironmentObject private var store: NoteStore
    @State private var range: StatsRange = .month
    @State private var offset = 0
    @State private var share: ShareImageItem?
    @State private var busy = false
    @State private var error: String?
    private var interval: DateInterval { StatsMath.interval(range: range, offset: offset) }
    private var summary: MediaSummary { MediaSummary(records: store.mediaRecords, interval: interval) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("书影统计周期", selection: $range) {
                    Text("月").tag(StatsRange.month); Text("年").tag(StatsRange.year)
                }.pickerStyle(.segmented).onChange(of: range) { _, _ in offset = 0 }
                HStack {
                    Button { offset -= 1 } label: { Image(systemName: "chevron.left").frame(width: 28, height: 28) }.buttonStyle(.glass)
                    Spacer()
                    Text(StatsMath.periodLabel(range: range, interval: interval)).font(.headline)
                    Spacer()
                    Button { offset += 1 } label: { Image(systemName: "chevron.right").frame(width: 28, height: 28) }
                        .buttonStyle(.glass).disabled(offset >= 0)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(String(summary.finished.count)).font(.system(size: 42, weight: .semibold, design: .rounded)).foregroundStyle(.blue)
                    Text("部 / 本看完").foregroundStyle(.secondary)
                }
                Text("只统计普通书影；状态为看完且有看完日期才计入。重看次数单独记录，不虚增完成条数。").font(.caption).foregroundStyle(.secondary)
                MediaDistribution(summary: summary)
                Text("本期封面墙").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 14) {
                    ForEach(summary.ordered) { record in
                        NavigationLink { MediaEditorView(record: record) } label: {
                            VStack { MediaCover(record: record, width: 90, height: 128); Text(record.title).font(.caption).lineLimit(2) }
                        }.buttonStyle(.plain)
                    }
                }
                Button { makeShare() } label: {
                    Label(busy ? "生成中…" : "分享本期书影报告", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }.buttonStyle(.glass).disabled(busy)
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
            }.padding(20)
        }
        .background(Color(.systemGroupedBackground)).navigationTitle("书影统计").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $share) { item in StatsSharePreviewView(image: item.image) }
    }

    private func makeShare() {
        let snapshot = summary
        let title = StatsMath.periodLabel(range: range, interval: interval)
        busy = true; error = nil
        Task {
            var images: [UUID: UIImage] = [:]
            // 报告最多展示 12 张，避免巨图/内存暴涨；数量分布仍计全部本期记录。
            for record in snapshot.ordered.prefix(12) {
                if let cover = await MediaShare.cover(for: record, store: store) { images[record.id] = cover }
            }
            let renderer = ImageRenderer(content: MediaSummaryShareCard(summary: snapshot, title: title, covers: images).environment(\.colorScheme, .light))
            renderer.scale = 2
            if let image = renderer.uiImage { share = ShareImageItem(image: image) } else { error = "报告生成失败，请重试" }
            busy = false
        }
    }
}

struct MediaStatsOverview: View {
    @EnvironmentObject private var store: NoteStore
    var body: some View {
        let month = MediaSummary(records: store.mediaRecords, interval: StatsMath.interval(range: .month, offset: 0))
        let year = MediaSummary(records: store.mediaRecords, interval: StatsMath.interval(range: .year, offset: 0))
        VStack(alignment: .leading, spacing: 14) {
            Text("书影记录").font(.headline)
            HStack {
                Text("本月看完 \(month.finished.count)").frame(maxWidth: .infinity)
                Text("今年看完 \(year.finished.count)").frame(maxWidth: .infinity)
            }.font(.subheadline).foregroundStyle(.blue)
            Text("今年评分（1–5 星）：" + year.ratings.map(String.init).joined(separator: " / ") + "；未评分 \(year.unrated)")
                .font(.caption).foregroundStyle(.secondary)
            Text(Array(MediaKind.allCases.enumerated()).map { index, kind in
                "\(kind.title) \(year.kinds[index])（\(year.finished.isEmpty ? 0 : year.kinds[index] * 100 / year.finished.count)%）"
            }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            NavigationLink("查看月年统计与分享") { MediaStatisticsView() }.buttonStyle(.glass)
        }.padding(18).noteSurface()
    }
}

private struct MediaDistribution: View {
    let summary: MediaSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("我的评分分布").font(.headline)
            ForEach(1...5, id: \.self) { value in
                HStack {
                    Text("\(value) 星").font(.caption).frame(width: 34, alignment: .leading)
                    ProgressView(value: Double(summary.ratings[value - 1]), total: Double(max(1, summary.finished.count))).tint(.blue)
                    Text(String(summary.ratings[value - 1])).font(.caption.monospacedDigit())
                }
            }
            Text("未评分 \(summary.unrated) 条").font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("类型占比").font(.headline)
            ForEach(Array(MediaKind.allCases.enumerated()), id: \.element) { index, kind in
                HStack {
                    Text(kind.title)
                    Spacer()
                    Text("\(summary.kinds[index]) · \(summary.finished.isEmpty ? 0 : summary.kinds[index] * 100 / summary.finished.count)%")
                        .monospacedDigit().foregroundStyle(.secondary)
                }.font(.subheadline)
            }
        }.padding(18).noteSurface()
    }
}

private struct MediaSummaryShareCard: View {
    let summary: MediaSummary
    let title: String
    let covers: [UUID: UIImage]
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title + " · 书影记录").font(.title2.bold())
            Text("看完 \(summary.finished.count) 部 / 本").font(.title3).foregroundStyle(.blue)
            MediaDistribution(summary: summary)
            // 固定三列，分享图离屏渲染不使用 Lazy 容器。
            let records = Array(summary.ordered.prefix(12))
            ForEach(0..<((records.count + 2) / 3), id: \.self) { row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<3, id: \.self) { column in
                        let index = row * 3 + column
                        if index < records.count {
                            let record = records[index]
                            VStack(alignment: .leading, spacing: 5) {
                                shareCover(covers[record.id], kind: record.kind, width: 108, height: 154)
                                Text(record.title).font(.caption).lineLimit(2)
                            }.frame(width: 108, alignment: .leading)
                        } else { Color.clear.frame(width: 108, height: 1) }
                    }
                }
            }
            if summary.finished.count > 12 { Text("封面展示最近 12 条，数量与分布统计全部本期记录。").font(.caption2).foregroundStyle(.secondary) }
            let credits = Array(Set(records.flatMap(\.credits))).sorted { $0.source < $1.source }
            ForEach(credits, id: \.self) { credit in Text("资料 / 封面：\(credit.source) · \(credit.notice)").font(.system(size: 8)).foregroundStyle(.secondary) }
        }.padding(28).frame(width: 420, alignment: .leading)
            .foregroundStyle(.black).background(Color(red: 0.96, green: 0.98, blue: 1))
    }
}
