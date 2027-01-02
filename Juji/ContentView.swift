import SwiftUI

/// 橘记底栏：笔记 / 书影 / 私密 / 设置 + 搜索圆圈。
/// 稳定的 Tab 标识；在根层监听切栏，编辑页也必须及时锁定私密。
/// 保留系统玻璃底栏，渲染闪动仍需容器录屏和独立签名对照验证。
struct ContentView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("笔记", systemImage: "note.text", value: 0) {
                NotesView()
            }
            Tab("书影", systemImage: "books.vertical", value: 4) { MediaLibraryView() }
            Tab("私密", systemImage: "lock", value: 1) {
                PrivateView()
            }
            Tab("设置", systemImage: "gearshape", value: 2) {
                SettingsView()
            }
            Tab(value: 3, role: .search) {
                SearchView()
            }
        }
        // 底栏闪动缓解（员工研判）：禁止底栏滚动缩起形变，
        // 切 tab 时少一层形变动画。容器因素仍可能导致闪，见回报。
        .tabBarMinimizeBehavior(.never)
        .animation(nil, value: selectedTab)
        .overlay {
            if store.recoveryBlocked {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.largeTitle)
                    Text("上次恢复未完成").font(.headline)
                    Text("已暂停读写以保护原数据。请保留 Documents 下的 .rollback 文件夹，交由 Luna 检查；不要删除或重装容器。")
                        .multilineTextAlignment(.center)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            }
        }
        .onChange(of: selectedTab) { old, new in
            if old == 1 && new != 1 { store.lockPrivate() }
        }
        .onChange(of: store.incomingBackupURL) { _, url in
            if url != nil { selectedTab = 2 }
        }
        .overlay {
            if scenePhase != .active {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.blue.opacity(0.55))
                        Text("橘记")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
            }
        }
        .alert("收到文件", isPresented: Binding(
            get: { store.incomingBackupNotice != nil },
            set: { if !$0 { store.incomingBackupNotice = nil } })) {
            Button("知道了", role: .cancel) { store.incomingBackupNotice = nil }
        } message: {
            Text(store.incomingBackupNotice ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                store.flush()
                store.lockPrivate()
            } else if phase == .inactive {
                store.flush()
            }
        }
    }
}
