import SwiftUI

/// 橘记液态玻璃材质（控件层专用，照橘听 GlassStyle，iOS 26 起步无回退分支）：
/// 只用于按钮、胶囊等控件层，正文区保持白卡+浅灰底，不满屏玻璃。
extension View {
    /// 玻璃背景。interactive=true 时带按压形变（按钮类控件）。
    func glassSurface<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        self
            .glassEffect(
                (interactive ? Glass.regular.interactive() : Glass.regular)
                    .tint(Color.blue.opacity(0.035)),
                in: shape)
            .overlay {
                shape.stroke(LinearGradient(colors: [.white.opacity(0.65), .blue.opacity(0.12)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.6)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.blue.opacity(0.07), radius: 7, y: 3)
    }

    func glassCapsule(interactive: Bool = false) -> some View {
        glassSurface(in: Capsule(), interactive: interactive)
    }

    /// 底栏附近的浮动控件改用普通材质（M4 排查底栏闪动）：
    /// 液态玻璃与底栏玻璃相邻时可能互相形变/重采样，先隔离这一变量。
    func floatingMaterial<S: Shape>(in shape: S) -> some View {
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape.stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
            }
            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
    }

    /// 右下「+」钮实色不透明背景（底栏闪动缓解）：
    /// 不再用毛玻璃/液态玻璃，紧贴底栏时不参与玻璃重采样。
    func solidFloating<S: Shape>(in shape: S) -> some View {
        self
            .background(Color(.secondarySystemGroupedBackground), in: shape)
            .overlay {
                shape.stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
            }
            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
    }

    /// Tab 页大标题（照橘听/橘读）：iOS 26 inlineLarge 紧贴状态栏下方。
    func tabTitleDisplayMode() -> some View {
        self.toolbarTitleDisplayMode(.inlineLarge)
    }

    /// 自写白卡样式：细边缘与浅投影，正文不叠加动态玻璃采样。
    func noteSurface(cornerRadius: CGFloat = 20) -> some View {
        background(Color(.secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.blue.opacity(0.07), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.025), radius: 10, y: 4)
    }
}

/// 与笔记页标签胶囊行等高的顶部占位（0.4.3，用户定位底栏闪动原因）：
/// 笔记页大标题下有胶囊行（胶囊高约 34 + 上下 padding 10 = 54），
/// 私密页没有这排，快速切 tab 时内容区上下窜、带动底栏观感闪动。
/// 没有胶囊行的页面补一块等高空白，四页顶部结构对齐。
struct TabTopBarPlaceholder: View {
    var body: some View {
        Color.clear
            .frame(height: 54)
            .accessibilityHidden(true)
    }
}
