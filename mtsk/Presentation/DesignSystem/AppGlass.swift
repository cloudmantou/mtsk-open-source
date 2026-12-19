import SwiftUI

/// 液态玻璃效果的开关模式。
///
/// - automatic：跟随系统——iOS 18+ 自动开启，更低版本自动关闭（默认）。
/// - on：始终开启（仍受系统版本下限约束，iOS 17 及以下无法开启）。
/// - off：始终关闭，界面回到加入玻璃效果之前的样子。
enum LiquidGlassMode: Int, CaseIterable {
    case automatic = 0
    case on = 1
    case off = 2

    var title: String {
        switch self {
        case .automatic: return String(localized: "自动（iOS 18+）")
        case .on: return String(localized: "始终开启")
        case .off: return String(localized: "关闭")
        }
    }
}

/// 液态玻璃的统一设置与系统能力判定。开关状态存放在 UserDefaults，
/// 每个 `appGlass` 调用点直接读取，切换后所有玻璃视图同步刷新。
enum LiquidGlassSettings {
    static let modeKey = "ui.liquidGlass.mode"
    static let defaultMode: LiquidGlassMode = .automatic

    /// 系统是否具备液态玻璃能力。原生玻璃是 iOS 26+，
    /// 材质模拟需要 iOS 18+ 的 Material；统一以下限 iOS 18 为准。
    static var systemSupportsGlass: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    /// 综合“用户选择”和“系统能力”后，最终是否启用玻璃效果。
    /// 低于 iOS 18 恒为 false（自动关闭），与用户选择无关。
    static func isEnabled(mode: LiquidGlassMode) -> Bool {
        guard systemSupportsGlass else { return false }
        return mode != .off
    }

    static func mode(fromRaw raw: Int) -> LiquidGlassMode {
        LiquidGlassMode(rawValue: raw) ?? defaultMode
    }
}

/// 全 App 玻璃质感参数中心：主色光泽、高光描边、投影统一从这里取值。
/// 原生玻璃（iOS 26）与材质模拟（iOS 18/19）共用同一套参数，改这一处全 App 一起变。
enum GlassSpec {
    // MARK: 通透度与光泽
    /// 调用点没传主色时的默认光泽。纯 `.regular` 在浅色/白色背景上几乎看不出玻璃，
    /// 加一层极淡白让它能"读"出玻璃质感，又不至于糊成色块。
    static let defaultSheen = Color.white.opacity(0.14)
    /// 材质模拟（iOS 18/19）时主色淡染强度。越低越通透（越能透出背后内容）。
    static let tintOpacity: Double = 0.16
    /// 抽屉材质模拟（iOS 18/19）时的主题色淡染，压得很淡保持通透。
    static let drawerTintOpacity: Double = 0.10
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

/// 把"液态玻璃是否生效"注入环境，供不直接支持 @AppStorage 刷新的
/// ButtonStyle / 文字色等读取（抽屉在开关两种状态下要用不同配色）。
private struct GlassEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var glassEnabled: Bool {
        get { self[GlassEnabledKey.self] }
        set { self[GlassEnabledKey.self] = newValue }
    }
}

/// 给视图加玻璃背景的统一 modifier。
///
/// 设计原则：
/// - 开启：iOS 26 用系统原生 `.glassEffect(.regular)`，叠加淡主色光泽 + 高光描边 + 柔和投影，
///   让玻璃在浅色背景上也能明显看出来；低版本用 `.ultraThinMaterial` + 主色淡染 + 高光描边 + 投影模拟。
/// - 关闭：`content` 原样返回（或仅在调用点显式给出 fallback 时补回原底色），
///   界面与没加玻璃功能时完全一致。
private struct AppGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let fallback: Color?
    let interactive: Bool

    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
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
        } else if let fallback {
            // 关闭：补回调用点原本的底色，和没开玻璃时一致。
            content.background(shape.fill(fallback))
        } else {
            content
        }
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
    ///   - fallback: 关闭玻璃时恢复的原底色；为 nil 时关闭态完全不改变视图。
    ///   - interactive: 按下时是否有系统的光效反馈（iOS 26+ 生效）。
    @ViewBuilder
    func appGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        fallback: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AppGlassShapeModifier(
            shape: shape,
            tint: tint,
            fallback: fallback,
            interactive: interactive
        ))
    }

    /// 给"已经有自己背景色"的控件叠加液态玻璃高光（描边 + 柔和投影）。
    /// 不改变控件原本的尺寸、配色和布局；关闭玻璃效果时完全无痕。
    /// 用于全局设计系统组件（分段控件、搜索栏等）表面的统一质感提升。
    func glassHighlight<S: InsettableShape>(in shape: S) -> some View {
        modifier(GlassHighlightModifier(shape: shape))
    }

    /// 纯透明玻璃：不铺任何底色、材质或模糊，只在形状边缘勾一圈受光高光 + 柔和投影，
    /// 让内容直接从玻璃下面透出来（悬浮 Dock 用的就是这种效果）。
    /// - Parameter fallback: 关闭玻璃时恢复的原底色；为 nil 时关闭态完全不改变视图。
    func clearGlass<S: InsettableShape>(in shape: S, fallback: Color? = nil) -> some View {
        modifier(ClearGlassModifier(shape: shape, fallback: fallback))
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

    /// 侧边栏抽屉的液态玻璃背景。
    /// - 开启：系统透明玻璃（iOS 26）/ 超薄材质淡染（低版本），透出后面的书架内容。
    /// - 关闭：`fallbackTint` 作为不透明底色铺满——即加入玻璃功能之前的原始抽屉。
    func drawerGlassBackground(fallbackTint: Color? = nil) -> some View {
        modifier(DrawerGlassBackgroundModifier(fallbackTint: fallbackTint))
    }
}

/// 抽屉玻璃背景实现：自读液态玻璃开关，和 Dock/顶栏共用同一套判定。
private struct DrawerGlassBackgroundModifier: ViewModifier {
    let fallbackTint: Color?
    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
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
        } else if let fallbackTint {
            // 关闭：回到原主题的不透明抽屉底色，一字不改。
            content.background(fallbackTint.ignoresSafeArea())
        } else {
            content
        }
    }

    /// 超薄材质 + 主题色淡染：iOS 18/19 兜底，保持通透又有主题辨识度。
    @ViewBuilder
    private func materialDrawer(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    if let fallbackTint {
                        Rectangle().fill(fallbackTint.opacity(GlassSpec.drawerTintOpacity))
                    }
                }
                .ignoresSafeArea()
            }
    }
}

/// `glassHighlight` 的实现：内部自读开关，content 就是被装饰的原视图，不会丢失层级。
private struct GlassHighlightModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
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
        } else {
            content
        }
    }
}

/// `clearGlass` 的实现：不铺任何底色/材质/模糊，只在形状边缘勾一圈受光高光 + 柔和投影。
/// 用于悬浮 Dock 这类需要"内容直接从下面透出来"的纯透明玻璃。
private struct ClearGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let fallback: Color?
    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.80),
                                     Color.white.opacity(0.22),
                                     Color.white.opacity(0.48)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                    .allowsHitTesting(false)
                }
                .shadow(color: Color.black.opacity(0.10), radius: 9, y: 3)
        } else if let fallback {
            content.background(shape.fill(fallback))
        } else {
            content
        }
    }
}

/// 沉浸式顶栏：开启液态玻璃时隐藏导航栏背景、内容延伸到栏下（上滑不被白 bar 截断）；
/// 关闭时什么都不做，保持系统原本的导航栏表现，做到"关闭后原样"。
struct ImmersiveNavigationModifier: ViewModifier {
    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
            if #available(iOS 16.0, *) {
                content.toolbarBackground(.hidden, for: .navigationBar)
            } else {
                content
            }
        } else {
            // 关闭态不叠加任何修饰符：默认导航栏本来就是可见的，显式 .visible 会覆盖掉
            // 其他页面主动隐藏导航栏的设定。
            content
        }
    }
}

/// 把相邻的玻璃元素放进同一个容器：iOS 26 上共享采样、靠近时融合；
/// 低版本或关闭开关时按普通排版渲染。
struct AppGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if enabled {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: spacing, content: content)
            } else {
                content()
            }
            #else
            content()
            #endif
        } else {
            content()
        }
    }
}
