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
/// 设计原则（本次回归简单）：
/// - 开启：只加系统自己的玻璃——iOS 26 用 `.glassEffect(.regular)`，
///   低版本用系统 `.ultraThinMaterial`。不叠任何自定义染色、高光、描边、投影。
/// - 关闭：`content` 原样返回（或仅在调用点显式给出 fallback 时补回原底色），
///   界面与没加玻璃功能时完全一致。
private struct AppGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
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
                // 纯系统原生玻璃：无色、无描边、无阴影，色散/折射全交给系统渲染。
                content.glassEffect(.regular.interactive(interactive), in: shape)
            } else {
                // iOS 18/19：系统超薄材质兜底，同样不带任何自定义装饰。
                content.background(shape.fill(.ultraThinMaterial))
            }
            #else
            content.background(shape.fill(.ultraThinMaterial))
            #endif
        } else if let fallback {
            // 关闭：补回调用点原本的底色，和没开玻璃时一致。
            content.background(shape.fill(fallback))
        } else {
            content
        }
    }
}

extension View {
    /// 给视图加上玻璃背景。
    /// - Parameters:
    ///   - shape: 玻璃的形状（胶囊、圆角矩形等）。
    ///   - tint: 兼容旧调用点而保留；现在玻璃恒为系统透明色，不再染色。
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
            fallback: fallback,
            interactive: interactive
        ))
    }

    /// 给"已经有自己背景色"的控件叠加系统材质。
    /// 开启时用系统超薄材质（iOS 26 原生玻璃），关闭时完全无痕。
    /// 不再叠加任何手绘描边、高光或投影。
    func glassHighlight<S: InsettableShape>(in shape: S) -> some View {
        modifier(GlassHighlightModifier(shape: shape))
    }

    /// 侧边栏抽屉的液态玻璃背景。
    /// - 开启：纯系统透明玻璃，透出后面的书架内容，不带任何底色染色。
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
                // 纯系统透明玻璃，透出背后书架；不染色、不加手绘高光。
                content
                    .background {
                        Rectangle()
                            .fill(.clear)
                            .glassEffect(.regular, in: Rectangle())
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

    @ViewBuilder
    private func materialDrawer(_ content: Content) -> some View {
        content.background(Rectangle().fill(.ultraThinMaterial).ignoresSafeArea())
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
            content.background(shape.fill(.ultraThinMaterial))
        } else {
            content
        }
    }
}

/// 沉浸式顶栏：开启液态玻璃时隐藏导航栏背景、内容延伸到栏下（上滑不被白 bar 截断）；
/// 关闭时恢复系统原本的导航栏表现，做到"关闭后原样"。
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
            content.hidesNavigationBarCompat(false)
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
