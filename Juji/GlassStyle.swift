import SwiftUI

/// iOS 26 系统原生材质。按钮优先 .buttonStyle(.glass)，其余控件直接 glassEffect。
/// 不再覆盖自行绘制的边缘、高光、描边或阴影。
extension View {
    /// 玻璃背景。interactive=true 时带按压形变（按钮类控件）。
    func glassSurface<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        self
            .glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
    }

    func glassCapsule(interactive: Bool = false) -> some View {
        glassSurface(in: Capsule(), interactive: interactive)
    }

    /// 共用编辑工具栏同样走系统液态玻璃。
    func floatingMaterial<S: Shape>(in shape: S) -> some View {
        glassSurface(in: shape)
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
