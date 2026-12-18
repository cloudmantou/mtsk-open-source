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
/// ButtonStyle / ShapeStyle 等读取（例如抽屉菜单行底色要随开关变通透）。
private struct GlassEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var glassEnabled: Bool {
        get { self[GlassEnabledKey.self] }
        set { self[GlassEnabledKey.self] = newValue }
    }
}

/// 全 App 玻璃质感参数中心。
///
/// 过去每个调用点各写各的数值（淡染强度、高光、描边、投影、圆角），
/// 深浅、厚薄不一致，看起来"不统一、不通透"。现在所有玻璃实现
/// （原生 / 材质模拟 / 抽屉 / 高光）统一从这里取值——改这一处，全 App 一起变。
enum GlassSpec {
    // MARK: 通透度（核心）
    /// 材质模拟时主色淡染强度。越低越通透（越能透出背后内容），越高越"实"。
    /// 从 0.32 降到 0.16：玻璃不再糊成一片色块。
    static let tintOpacity: Double = 0.16
    /// 抽屉面积大，主色淡染要更淡，否则整块发闷、看不出透。
    static let drawerTintOpacity: Double = 0.12
    /// 抽屉菜单行：玻璃开启时行底色的不透明度。
    /// 从"完全不透明"降到 0.34，底下的玻璃才透得上来；关闭时恢复 1.0。
    static let drawerRowOpacity: Double = 0.34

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

    // MARK: 抽屉右缘高光条（勾出玻璃与内容的分界）
    static let edgeHighlight: Double = 0.26
    static let edgeWidth: CGFloat = 1.5
}

/// 给视图加玻璃背景的统一 modifier。所有页面只调 `appGlass`，
/// 不直接写 `glassEffect`，这样系统版本兜底与开关切换都只改这一处。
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
            // 原生调用必须与 `#available` 检查在同一个函数体内，
            // 否则 Swift 不会把可用性上下文传递进子方法。
            // compiler(>=6.2) 是为了在旧版 Xcode（无 iOS 26 SDK）上也能编译：
            // 那种构建只用于应急出包，走下面的材质兜底，不含系统原生玻璃。
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if let tint {
                    content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
                } else {
                    content.glassEffect(.regular.interactive(interactive), in: shape)
                }
            } else {
                simulatedGlass(content)
            }
            #else
            simulatedGlass(content)
            #endif
        } else {
            legacy(content)
        }
    }
    /// iOS 18/19：用超薄材质 + 高光描边 + 柔和投影模拟液态玻璃观感。
    /// 有主色时在磨砂层上叠一层半透明主色，得到“有色玻璃”。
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

    /// 关闭开关或系统版本过低：回到加入玻璃效果之前的兜底样式。
    @ViewBuilder
    private func legacy(_ content: Content) -> some View {
        if let fallback {
            content.background(shape.fill(fallback))
        } else {
            content.background(shape.fill(.ultraThinMaterial))
        }
    }
}

extension View {
    /// 给视图加上玻璃背景。
    /// - Parameters:
    ///   - shape: 玻璃的形状（胶囊、圆角矩形等）。
    ///   - tint: 彩色玻璃的主色；为 nil 时是普通玻璃。
    ///   - fallback: 关闭玻璃效果时使用的填充色；为 nil 时用超薄材质。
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

    /// 给“已经有自己背景色”的控件叠加一层液态玻璃高光（描边 + 顶部微光 + 柔和投影）。
    /// 不改变控件原本的尺寸、配色和布局；关闭玻璃效果或系统版本过低时完全无痕。
    /// 用于全局设计系统组件（分段控件、搜索栏、图标按钮、卡片等）表面的统一质感提升。
    func glassHighlight<S: InsettableShape>(in shape: S) -> some View {
        modifier(GlassHighlightModifier(shape: shape))
    }

    /// 侧边栏抽屉的液态玻璃背景：随液态玻璃开关统一生效。
    /// 开启时用主题色淡染的原生玻璃（能透出后面的书架内容），关闭时回退到传入的不透明底色。
    /// - Parameters:
    ///   - tint: 玻璃的主题色淡染；为 nil 用中性玻璃。
    ///   - fallback: 关闭玻璃时的不透明底色（各主题原本的背景色）。
    func drawerGlassBackground(tint: Color? = nil, fallback: Color) -> some View {
        modifier(DrawerGlassBackgroundModifier(tint: tint, fallback: fallback))
    }
}

/// 抽屉玻璃背景实现：自读液态玻璃开关，和 Dock/顶栏共用同一套判定。
private struct DrawerGlassBackgroundModifier: ViewModifier {
    let tint: Color?
    let fallback: Color
    @AppStorage(LiquidGlassSettings.modeKey) private var modeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var enabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: modeRaw))
    }

    func body(content: Content) -> some View {
        if enabled {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content
                    .background {
                        ZStack(alignment: .trailing) {
                            if let tint {
                                Rectangle()
                                    .fill(.clear)
                                    .glassEffect(.regular.tint(tint.opacity(GlassSpec.drawerTintOpacity)), in: Rectangle())
                            } else {
                                Rectangle()
                                    .fill(.clear)
                                    .glassEffect(.regular, in: Rectangle())
                            }
                            // 右缘高光：玻璃面板的受光边，勾出与内容的分界。
                            Rectangle()
                                .fill(LinearGradient(colors: [.clear, Color.white.opacity(GlassSpec.edgeHighlight)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: GlassSpec.edgeWidth)
                        }
                        .ignoresSafeArea()
                    }
            } else {
                simulatedDrawer(content)
            }
            #else
            simulatedDrawer(content)
            #endif
        } else {
            content.background(fallback.ignoresSafeArea())
        }
    }

    /// iOS 18/19：超薄材质 + 主题色淡染 + 右缘高光模拟玻璃。
    @ViewBuilder
    private func simulatedDrawer(_ content: Content) -> some View {
        content
            .background {
                ZStack(alignment: .trailing) {
                    Rectangle().fill(.ultraThinMaterial)
                    if let tint { Rectangle().fill(tint.opacity(GlassSpec.drawerTintOpacity)) }
                    Rectangle()
                        .fill(LinearGradient(colors: [.clear, Color.white.opacity(GlassSpec.edgeHighlight)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: GlassSpec.edgeWidth)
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
                }
                .shadow(color: Color.black.opacity(GlassSpec.shadowOpacity),
                        radius: GlassSpec.shadowRadius, y: GlassSpec.shadowY)
        } else {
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
