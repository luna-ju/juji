import SwiftUI
import UIKit
import Photos

/// 记录统计（M3，照橘读 StatsView 形态）：日/周/月/年/全部、翻上一期、
/// 柱状图点选气泡、分享图。口径：只记普通笔记，私密不计；
/// 普通笔记按编辑日流水，日记的字数与新建按 diaryDate 分桶
/// （effectiveStatsDays 已扣除日记原流水归属，防双计）。
struct StatsView: View {
    @EnvironmentObject private var store: NoteStore
    @State private var range: StatsRange = .week
    @State private var offset = 0
    @State private var selectedBar: Int?
    @State private var shareItem: ShareImageItem?
    @State private var totalWordText = "计算中"

    private var interval: DateInterval {
        StatsMath.interval(range: range, offset: offset)
    }
    /// 有效统计日：柱子/本期字数/本期新建/分享图统一走这一份
    @State private var effectiveDays: [DailyStat] = []
    @State private var calculatedInput: StatsInput?
    private var bars: [StatBar] {
        StatsMath.bars(range: range, interval: interval, days: effectiveDays)
    }
    private var periodWords: Int {
        StatsMath.totalWords(days: effectiveDays, interval: interval)
    }
    private var periodCreated: Int {
        StatsMath.totalCreated(days: effectiveDays, interval: interval)
    }
    private var periodTodo: Int {
        store.statsDays.reduce(0) { sum, stat in
            guard let date = StatsMath.date(fromDayKey: stat.day),
                  date >= interval.start && date < interval.end else { return sum }
            return sum + stat.todoDelta
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if store.hasUnattributedHistory {
                    Text("部分旧统计缺少逐篇归属，保留原流水；有明确归属的日记字数和新建随日记日期移动。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Picker("统计范围", selection: $range) {
                    ForEach(StatsRange.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: range) { _, _ in
                    offset = 0
                    selectedBar = nil
                }

                if range != .all {
                    HStack {
                        Button { offset -= 1; selectedBar = nil } label: {
                            Image(systemName: "chevron.left").frame(width: 36, height: 36)
                        }
                        Spacer()
                        Text(StatsMath.periodLabel(range: range, interval: interval))
                            .font(.headline)
                        Spacer()
                        Button { offset += 1; selectedBar = nil } label: {
                            Image(systemName: "chevron.right").frame(width: 36, height: 36)
                        }
                        .disabled(offset >= 0)
                        .opacity(offset >= 0 ? 0.3 : 1)
                    }
                }

                HStack(spacing: 12) {
                    statCard(title: "本期字数", value: "\(periodWords)")
                    statCard(title: "本期新建", value: "\(periodCreated) 篇")
                    statCard(title: "待办完成", value: "\(periodTodo)")
                }
                HStack(spacing: 12) {
                    statCard(title: "笔记总数", value: "\(store.visibleNoteCount) 篇")
                    statCard(title: "总字数", value: totalWordText)
                    statCard(title: "记录天数", value: "\(effectiveDays.filter { $0.hasActivity }.count) 天")
                }

                if calculatedInput != StatsInput(days: store.statsDays, entries: store.diaryStatEntries) {
                    ProgressView("正在计算统计…")
                } else if bars.contains(where: { $0.words > 0 }) {
                    barChart
                } else {
                    Text("这个区间还没有记录\n写点什么，柱子就会长出来")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 24)
                }

                Text("统计只记普通笔记，私密不计；日记按日记日期计字数与新建，补记以前的日记柱子落在那天，普通笔记按编辑日记。删笔记不回扣历史。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("记录统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { share() } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("分享记录报告")
                .disabled(calculatedInput != StatsInput(days: store.statsDays, entries: store.diaryStatEntries))
            }
        }
        .sheet(item: $shareItem) { item in
            StatsSharePreviewView(image: item.image)
        }
        .task(id: StatsInput(days: store.statsDays, entries: store.diaryStatEntries)) {
            let input = StatsInput(days: store.statsDays, entries: store.diaryStatEntries)
            let result = await Task.detached(priority: .userInitiated) {
                StatsMath.effectiveDays(flowDays: input.days, diaryEntries: input.entries)
            }.value
            guard !Task.isCancelled else { return }
            effectiveDays = result
            calculatedInput = input
        }
        .task(id: store.notes.map(\.body)) {
            let bodies = store.notes.filter { !$0.isEmptyContent }.map { $0.body }
            let total = await Task.detached(priority: .userInitiated) {
                bodies.reduce(0) { $0 + $1.filter { !$0.isWhitespace }.count }
            }.value
            guard !Task.isCancelled else { return }
            totalWordText = "\(total)"
        }
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .noteSurface(cornerRadius: 14)
    }

    private var barChart: some View {
        let maxWords = max(1, bars.map { $0.words }.max() ?? 1)
        return VStack(spacing: 6) {
            GeometryReader { geo in
                if let selectedBar, bars.indices.contains(selectedBar), !bars.isEmpty {
                    let center = geo.size.width * (CGFloat(selectedBar) + 0.5) / CGFloat(bars.count)
                    Text("\(bars[selectedBar].detailLabel) · \(bars[selectedBar].words) 字")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 8))
                        .fixedSize()
                        .position(x: min(max(center, 70), geo.size.width - 70), y: 16)
                }
            }
            .frame(height: 36)
            HStack(alignment: .bottom, spacing: bars.count > 14 ? 2 : 6) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(bar.words > 0 ? Color.blue : Color(.systemGray5))
                            .frame(height: max(3, 110 * CGFloat(bar.words) / CGFloat(maxWords)))
                        if bars.count <= 14 && !bar.label.isEmpty {
                            Text(bar.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedBar = index }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(bar.detailLabel)，\(bar.words) 字")
                    .accessibilityAddTraits(.isButton)
                }
            }
            .frame(height: 140, alignment: .bottom)
        }
        .padding(16)
        .noteSurface(cornerRadius: 20)
    }

    private func share() {
        let title: String
        switch range {
        case .day: title = "今日记录"
        case .week: title = "本周记录"
        case .month: title = "本月记录"
        case .year: title = "今年记录"
        case .all: title = "全部记录"
        }
        let avatarURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("avatar.jpg")
        let card = StatsShareCard(
            avatar: UIImage(contentsOfFile: avatarURL.path),
            nickname: UserDefaults.standard.string(forKey: "profile.name") ?? "小橘",
            rangeTitle: "\(title) · \(StatsMath.periodLabel(range: range, interval: interval))",
            totalText: "\(periodWords) 字",
            daysText: "新建 \(periodCreated) 篇 · 记录 \(effectiveDays.filter { $0.hasActivity }.count) 天 · 待办完成 \(store.doneTodoTotal)",
            bars: bars)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        if let image = renderer.uiImage {
            shareItem = ShareImageItem(image: image)
        }
    }
}

struct ShareImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 分享图（只含普通笔记统计，不含私密内容）。
struct StatsShareCard: View {
    let avatar: UIImage?
    let nickname: String
    let rangeTitle: String
    let totalText: String
    let daysText: String
    let bars: [StatBar]

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 14) {
                Group {
                    if let avatar {
                        Image(uiImage: avatar).resizable().scaledToFill()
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
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(nickname)的记录报告").font(.title3.weight(.bold))
                    Text(rangeTitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 8) {
                Text(totalText)
                    .font(.system(size: 36, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(daysText).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            barChart
            Text("橘记 · 随手记点什么")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(36)
        .frame(width: 450)
        .background(Color(.systemGroupedBackground))
    }

    private var barChart: some View {
        let maxWords = max(1, bars.map { $0.words }.max() ?? 1)
        return HStack(alignment: .bottom, spacing: bars.count > 14 ? 2 : 8) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(bar.words == maxWords && bar.words > 0
                              ? Color.blue : Color.blue.opacity(0.35))
                        .frame(height: max(6, 110 * CGFloat(bar.words) / CGFloat(maxWords)))
                    if bars.count <= 14 && !bar.label.isEmpty {
                        Text(bar.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 140, alignment: .bottom)
        .padding(20)
        .noteSurface(cornerRadius: 20)
    }
}

/// 分享图预览：保存到相册 / 分享。
struct StatsSharePreviewView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var saved = false
    @State private var saving = false
    @State private var saveError: String?
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(16)
            }
            .navigationTitle("记录报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let saveError { Text(saveError).font(.footnote).foregroundStyle(.red) }
                    HStack(spacing: 12) {
                    Button {
                        saveToPhotos()
                    } label: {
                        Label(saved ? "已保存" : saving ? "保存中…" : "保存到相册",
                              systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saved || saving)
                    Button {
                        showShare = true
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background(.bar)
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [image])
            }
        }
    }

    private func saveToPhotos() {
        saving = true
        saveError = nil
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in saving = false; saveError = "未获相册写入权限，可使用分享保存。" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                Task { @MainActor in
                    saving = false
                    saved = success
                    saveError = success ? nil : (error?.localizedDescription ?? "保存失败，请重试。")
                }
            }
        }
    }
}
