import SwiftUI

@main
struct JujiApp: App {
    @StateObject private var store = NoteStore()
    @AppStorage("app.appearance") private var appearance = "system"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    // 外部文件先存 Inbox，设置页提供该文件的直接恢复入口。
                    // 容器内分享目标可能是 LiveContainer 本身，此路不保证通。
                    store.stageIncomingBackup(from: url)
                }
                .preferredColorScheme(appearance == "dark" ? .dark
                                      : appearance == "light" ? .light : nil)
        }
    }
}
