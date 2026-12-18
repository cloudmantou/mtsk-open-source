import SwiftUI
import Foundation

// MARK: - 全新书架界面开关

/// 全新书架界面（底部 Dock + 沉浸顶栏）的开关模式。
/// - automatic：跟随系统——iOS 26+ 自动开启，更低版本自动关闭（默认）。
/// - on：始终开启（仍受系统版本下限约束，iOS 25 及以下无法开启）。
/// - off：始终关闭，界面回到加入新界面之前的样子。
enum HomeDockMode: Int, CaseIterable {
    case automatic = 0
    case on = 1
    case off = 2

    var title: String {
        switch self {
        case .automatic: return String(localized: "自动（iOS 26+）")
        case .on: return String(localized: "始终开启")
        case .off: return String(localized: "关闭")
        }
    }
}

/// 全新界面的统一设置与系统能力判定，仿 `LiquidGlassSettings`。
enum HomeDockSettings {
    // v2：旧 key(ui.homeDock.mode) 在老版本默认 automatic，覆盖安装的真机上会残留
    // 开启值，导致打磨中的新界面被意外激活并白屏。换新 key 让旧残留彻底失效，
    // 覆盖安装也必然按默认(.off)走；用户仍可在设置里手动开启（写入 v2 key）。
    static let modeKey = "ui.homeDock.mode.v2"
    /// 默认关闭：全新界面仍在打磨（新界面已知在部分系统/主题下有渲染异常），
    /// 用户可在设置里手动开启，异常时也能一键退回旧界面，不至于整个 App 用不了。
    static let defaultMode: HomeDockMode = .off

    /// 新界面所需下限 iOS 26（全屏手势 + 新液态玻璃）。
    static var systemSupportsNewUI: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    static func isEnabled(mode: HomeDockMode) -> Bool {
        guard systemSupportsNewUI else { return false }
        return mode != .off
    }

    static func mode(fromRaw raw: Int) -> HomeDockMode {
        HomeDockMode(rawValue: raw) ?? defaultMode
    }
}

// MARK: - 底部 Dock 图标

/// Dock 图标一律用 iOS 原生 SF Symbols，不自绘：跟随系统字体、动态字体和深浅色。
enum HomeDockIcon: String {
    case shelf, discover, stats, search, sort, check, grid, menu

    var systemImage: String {
        switch self {
        case .shelf: return "books.vertical"
        case .discover: return "safari"
        case .stats: return "chart.bar.xaxis"
        case .search: return "magnifyingglass"
        case .sort: return "arrow.up.arrow.down"
        case .check: return "checkmark"
        case .grid: return "square.grid.2x2"
        case .menu: return "line.3.horizontal"
        }
    }
}

// MARK: - 底部 Dock

/// 底部胶囊操作栏：书架 / 发现 / 统计 + 搜索 + 添加。
/// 支持久置自动收缩、果冻玻璃质感、胶囊选中态。
struct HomeDockView: View {
    @Binding var mode: HomeMode
    /// 是否显示「统计」标签（跟随原设置，"关闭阅读统计"时隐藏，保持功能一致）。
    let showsStats: Bool
    let onSearch: () -> Void
    /// 导入动作：展开态的「+」用原生 Menu 展示（带图标、锚定按钮、原生弹出动画）。
    let importActions: HomeImportActions
    /// 外部交互信号（屏幕任意触摸/滚动时由父层递增），收到即展开，避免只能点小加号展开。
    @Binding var expandSignal: Int

    @State private var shrunk = false
    @State private var idleWork: DispatchWorkItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var idleInterval: TimeInterval { 5 }

    /// 可切换的页面顺序（滑动选中用），统计关闭时不含统计。
    private var switchableModes: [HomeMode] {
        showsStats ? [.bookshelf, .discover, .stats] : [.bookshelf, .discover]
    }

    /// 在 Dock 上横向滑动切换页面：左滑下一个、右滑上一个，跨过阈值即生效。
    private func switchMode(by delta: Int) {
        guard let current = switchableModes.firstIndex(of: mode) else { return }
        let target = min(max(current + delta, 0), switchableModes.count - 1)
        if target != current {
            mode = switchableModes[target]
            AppHaptics.light()
        }
        resetIdle()
    }

    var body: some View {
        HStack(spacing: 2) {
            if !shrunk {
                dockTab(.shelf, title: String(localized: "书架"), page: .bookshelf)
                dockTab(.discover, title: String(localized: "发现"), page: .discover)
                if showsStats {
                    dockTab(.stats, title: String(localized: "统计"), page: .stats)
                }
                Capsule().fill(HomeDockTokens.hairline).frame(width: 1, height: 26).padding(.horizontal, 6)
                dockAction(.search, label: String(localized: "搜索"), action: onSearch)
            }
            addButton
        }
        .padding(.horizontal, 10)
        .frame(height: shrunk ? 58 : 66)
        .background(HomeDockGlassBackground())
        .clipShape(Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        // 收缩态只留加号：44 圆钮 + 左右各 10 padding = 64，给 66 避免挤压。
        // 老大要求：展开/收缩都靠右，不留中间的半截胶囊。
        .frame(maxWidth: shrunk ? 66 : .infinity, alignment: .trailing)
        .animation(AppMotion.navigation(reduceMotion: reduceMotion), value: shrunk)
        .onAppear { resetIdle() }
        .onDisappear { idleWork?.cancel() }
        // 屏幕任意位置触摸/滚动时父层递增信号，这里展开并重新计时。
        .onChangeCompat(of: expandSignal) { _ in resetIdle() }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    resetIdle()
                    // 收缩态只有加号，不参与页面切换。
                    guard !shrunk else { return }
                    let dx = value.translation.width
                    if dx < -36 {
                        switchMode(by: 1)   // 左滑 → 下一个
                    } else if dx > 36 {
                        switchMode(by: -1)  // 右滑 → 上一个
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.dock")
    }

    /// 加号用系统 SF Symbol 的纯「+」。
    /// 收缩态：点它只展开 Dock；展开态：原生 Menu，从按钮位置弹出带图标的菜单，
    /// 锚定位置和弹出动画都跟系统一致，不再用居中的 confirmationDialog。
    @ViewBuilder
    private var addButton: some View {
        if shrunk {
            Button { expand() } label: { addPlusGlyph }
                .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
                .accessibilityLabel(String(localized: "展开"))
                .accessibilityIdentifier("home.dock.add")
        } else {
            // Menu 自带原生按压与弹出反馈，不套自定义 ButtonStyle，保持系统原生手感。
            Menu {
                HomeImportMenuItems(actions: importActions)
            } label: {
                addPlusGlyph
            }
            .accessibilityLabel(String(localized: "添加"))
            .accessibilityIdentifier("home.dock.add")
        }
    }

    private var addPlusGlyph: some View {
        Image(systemName: "plus")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Circle().fill(HomeDockTokens.accent))
            .contentShape(Circle())
            .shadow(color: HomeDockTokens.accent.opacity(0.3), radius: 6, y: 3)
    }

    @ViewBuilder
    private func dockTab(_ icon: HomeDockIcon, title: String, page: HomeMode) -> some View {
        let selected = mode == page
        Button {
            mode = page
            resetIdle()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon.systemImage)
                    .font(.system(size: 21, weight: selected ? .semibold : .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(selected ? HomeDockTokens.accent : HomeDockTokens.iconIdle)
                    .frame(height: 23)
                Text(title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? HomeDockTokens.accent : HomeDockTokens.iconIdle)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                if selected {
                    // 选中态果冻胶囊：原生玻璃 + 半透明强调色 + 高光描边，
                    // 弹簧过渡是"果冻"手感的关键（缩放回弹），跟随减弱动态效果设置。
                    Capsule(style: .continuous)
                        .fill(HomeDockTokens.accentSoft)
                        .appGlass(in: Capsule(style: .continuous), fallback: HomeDockTokens.solidFallback)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.7), lineWidth: 0.9)
                        )
                        .shadow(color: HomeDockTokens.accent.opacity(0.22), radius: 6, y: 2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.7).combined(with: .opacity),
                            removal: .scale(scale: 0.85).combined(with: .opacity)
                        ))
                        .animation(.spring(response: 0.34, dampingFraction: 0.5), value: selected)
                }
            }
            .scaleEffect(selected ? 1.04 : 1.0)
            .animation(.spring(response: 0.34, dampingFraction: 0.5), value: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("home.dock.\(page.accessibilityKey)")
    }

    @ViewBuilder
    private func dockAction(_ icon: HomeDockIcon, label: String, action: @escaping () -> Void) -> some View {
        Button {
            resetIdle()
            action()
        } label: {
            Image(systemName: icon.systemImage)
                .font(.system(size: 21, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(HomeDockTokens.iconActive)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(label)
        .accessibilityIdentifier("home.dock.\(icon.rawValue)")
    }

    private func expand() {
        withAnimation(AppMotion.navigation(reduceMotion: reduceMotion)) { shrunk = false }
        resetIdle()
    }

    private func resetIdle() {
        idleWork?.cancel()
        withAnimation(AppMotion.navigation(reduceMotion: reduceMotion)) { shrunk = false }
        let work = DispatchWorkItem {
            withAnimation(AppMotion.navigation(reduceMotion: reduceMotion)) { shrunk = true }
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleInterval, execute: work)
    }
}

// MARK: - 玻璃背景（对齐 AppGlass 参数）

/// Dock 底板：走全局统一的 `appGlass`（iOS 26 原生 glassEffect，低版本材质兜底），
/// 再叠多层高光/描边/投影，让"果冻玻璃"在深色背景上也明显可见（纯 regular 玻璃在黑底上几乎看不见）。
private struct HomeDockGlassBackground: View {
    var body: some View {
        Capsule(style: .continuous)
            // 传淡色调：原生玻璃在 iOS 26 得到有色质感，低版本模拟玻璃也有底色，开关关闭时走 fallback。
            .appGlass(in: Capsule(style: .continuous),
                      tint: Color.white.opacity(0.14),
                      fallback: HomeDockTokens.solidFallback)
            .overlay {
                // 顶部高光带：模拟玻璃上缘的光线折射，是"果冻感"的主要来源。
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), Color.white.opacity(0.05), Color.clear],
                            startPoint: .top, endPoint: .center
                        )
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                // 清晰的高光描边：深色模式也能勾出玻璃轮廓。
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.75), Color.white.opacity(0.12)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
    }
}

// MARK: - 样式 token

private enum HomeDockTokens {
    static let accent = Color(uiColor: UIColor(named: "AccentColor") ?? .systemRed)
    static let accentSoft = accent.opacity(0.13)
    static let iconIdle = Color.secondary.opacity(0.75)
    static let iconActive = Color.primary
    static let hairline = Color.primary.opacity(0.09)
    static let solidFallback = Color(uiColor: .secondarySystemBackground)
}

/// 果冻按压：按压缩放 + 弹簧回弹，跟随系统减弱动态效果设置。
private struct HomeDockPressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? (reduceMotion ? 1 : 0.88) : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

// MARK: - 沉浸式顶栏（标题 + 菜单）

/// 新界面统一沉浸式顶栏：左侧大标题 + 可选副标题，右侧独立玻璃按钮。
/// 三页（书架/发现/统计）共用，保证每一页都是同一套沉浸外观。
struct HomeDockHeader: View {
    let title: String
    var subtitle: String? = String(localized: "晚上好，接着读吧")
    /// 右侧按钮；传 nil 则不显示（统计页用）。
    var actionIcon: String? = "line.3.horizontal"
    var actionLabel: String = String(localized: "打开菜单")
    var actionIdentifier: String = "root.drawer.button"
    let onAction: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(HomeDockTokens.iconActive)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let actionIcon {
                Button(action: onAction) {
                    Image(systemName: actionIcon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(HomeDockTokens.iconActive)
                        .frame(width: 42, height: 42)
                        // 走全局统一的玻璃入口：iOS 26 用原生 glassEffect，低版本用材质兜底，
                        // 不在这里手写 Material，避免与原生玻璃混用出问题。
                        .appGlass(in: Circle(), fallback: HomeDockTokens.solidFallback)
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(0.62), lineWidth: 0.8)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
                .shadow(color: .black.opacity(0.10), radius: 7, y: 3)
                .accessibilityLabel(actionLabel)
                .accessibilityIdentifier(actionIdentifier)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }
}
