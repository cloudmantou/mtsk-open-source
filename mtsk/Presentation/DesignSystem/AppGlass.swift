import SwiftUI

/// 全 App 玻璃质感参数中心：主色光泽、高光描边、投影统一从这里取值。
/// 原生玻璃（iOS 26）与材质模拟（iOS 18/19）共用同一套参数，改这一处全 App 一起变。
enum GlassSpec {
    // MARK: 通透度与光泽
    /// 调用点没传主色时的默认光泽。纯 `.regular` 在浅色/白色背景上几乎看不出玻璃，
    /// 加一层极淡白让它能"读"出玻璃质感，又不至于糊成色块。
    static let defaultSheen = Color.white.opacity(0.14)
    /// 材质模拟（iOS 18/19）时主色淡染强度。越低越通透（越能透出背后内容）。
    static let tintOpacity: Double = 0.16
    /// 抽屉原生玻璃（iOS 26）上的极淡光泽，让整片抽屉在浅色书架上也能看出玻璃。
    static let drawerSheen = Color.white.opacity(0.06)

    // MARK: 高光描边
    /// 玻璃边缘受光渐变的亮端 / 暗端。
    static let highlightLeading: Double = 0.72
    static let highlightTrailing: Double = 0.06
    /// 描边线宽。
    static let strokeWidth: CGFloat = 0.8

    // MARK: 投影（越低越轻盈通透）
    static let shadowOpacity: Double = 0.10
    static let shadowRadius: CGFloat = 10
    static let shadowY: CGFloat = 4
}

/// 给视图加玻璃背景的统一 modifier。
///
/// - iOS 26：系统原生 `.glassEffect(.regular)`，叠加淡主色光泽 + 高光描边 + 柔和投影，
///   让玻璃在浅色背景上也能明显看出来。
/// - iOS 18/19（或旧版 Xcode 应急出包）：`.ultraThinMaterial` + 主色淡染 + 高光描边 + 投影模拟。
private struct AppGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 系统原生玻璃 + 主色光泽（未指定时用默认光泽）+ 高光描边/投影。
            // 原生调用必须与 `#available` 检查在同一个函数体内，不抽子方法。
            content
                .glassEffect(.regular.tint(tint ?? GlassSpec.defaultSheen).interactive(interactive), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(GlassSpec.highlightLeading),
                                     Color.white.opacity(GlassSpec.highlightTrailing)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: GlassSpec.strokeWidth
                    )
                    .allowsHitTesting(false)
                }
                .shadow(color: Color.black.opacity(GlassSpec.shadowOpacity),
                        radius: GlassSpec.shadowRadius, y: GlassSpec.shadowY)
        } else {
            // iOS 18/19：超薄材质 + 主色淡染 + 高光描边 + 柔和投影模拟液态玻璃观感。
            simulatedGlass(content)
        }
        #else
        simulatedGlass(content)
        #endif
    }

    /// iOS 18/19（或旧版 Xcode 应急出包）：材质模拟玻璃，观感与原生玻璃保持同一套语言。
    @ViewBuilder
    private func simulatedGlass(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(GlassSpec.tintOpacity))
                    }
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(GlassSpec.highlightLeading),
                                     Color.white.opacity(GlassSpec.highlightTrailing)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: GlassSpec.strokeWidth
                    )
                }
                .shadow(color: Color.black.opacity(GlassSpec.shadowOpacity),
                        radius: GlassSpec.shadowRadius, y: GlassSpec.shadowY)
            }
    }
}

extension View {
    /// 给视图加上玻璃背景。
    /// - Parameters:
    ///   - shape: 玻璃的形状（胶囊、圆角矩形等）。
    ///   - tint: 玻璃的主色；为 nil 时使用 `GlassSpec.defaultSheen` 的极淡光泽。
    ///   - interactive: 按下时是否有系统的光效反馈（iOS 26+ 生效）。
    @ViewBuilder
    func appGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AppGlassShapeModifier(
            shape: shape,
            tint: tint,
            interactive: interactive
        ))
    }

    /// 给"已经有自己背景色"的控件叠加液态玻璃高光（描边 + 柔和投影）。
    /// 不改变控件原本的尺寸、配色和布局。
    /// 用于全局设计系统组件（分段控件、搜索栏等）表面的统一质感提升。
    func glassHighlight<S: InsettableShape>(in shape: S) -> some View {
        modifier(GlassHighlightModifier(shape: shape))
    }

    /// 沉浸式滚动：iOS 26 起系统会给贴顶滚动的 ScrollView 自动叠一层「滚动边缘效果」
    /// （顶部渐隐/模糊带），把内容盖住。真正沉浸要内容从状态栏下直接透出来，这里显式关掉。
    @ViewBuilder
    func hideTopScrollEdgeWhenImmersive(_ immersive: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(immersive, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// 侧边栏抽屉的液态玻璃背景：系统透明玻璃（iOS 26）/ 超薄材质（低版本），透出后面的书架内容。
    func drawerGlassBackground() -> some View {
        modifier(DrawerGlassBackgroundModifier())
    }
}

/// 抽屉玻璃背景实现。
private struct DrawerGlassBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 系统透明玻璃 + 极淡光泽，透出背后书架；色散/折射交给系统渲染。
            content
                .background {
                    Rectangle()
                        .fill(.clear)
                        .glassEffect(.regular.tint(GlassSpec.drawerSheen), in: Rectangle())
                        .ignoresSafeArea()
                }
        } else {
            materialDrawer(content)
        }
        #else
        materialDrawer(content)
        #endif
    }

    /// 超薄材质：iOS 18/19 兜底，保持通透。
    @ViewBuilder
    private func materialDrawer(_ content: Content) -> some View {
        content
            .background {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
            }
    }
}

/// `glassHighlight` 的实现：content 就是被装饰的原视图，不会丢失层级。
private struct GlassHighlightModifier<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(GlassSpec.highlightLeading),
                                 Color.white.opacity(GlassSpec.highlightTrailing)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: GlassSpec.strokeWidth
                )
                .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(GlassSpec.shadowOpacity),
                    radius: GlassSpec.shadowRadius, y: GlassSpec.shadowY)
    }
}

/// 沉浸式顶栏：隐藏导航栏背景、内容延伸到栏下（上滑不被白 bar 截断）。
struct ImmersiveNavigationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.toolbarBackground(.hidden, for: .navigationBar)
        } else {
            content
        }
    }
}
