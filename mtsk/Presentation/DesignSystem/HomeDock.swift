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

/// 全新界面的统一设置与系统能力判定。
enum HomeDockSettings {
    // v2：旧 key(ui.homeDock.mode) 在老版本默认 automatic，覆盖安装的真机上会残留
    // 开启值，导致打磨中的新界面被意外激活并白屏。换新 key 让旧残留彻底失效，
    // 覆盖安装也必然按默认(.off)走；用户仍可在设置里手动开启（写入 v2 key）。
    static let modeKey = "ui.homeDock.mode.v2"
    /// 默认跟随系统：iOS 26+ 自动开启，更低版本自动关闭；用户仍可在设置里强制开关。
    static let defaultMode: HomeDockMode = .automatic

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
/// 支持滑动收缩（页面上滑收起为加号胶囊、下滑展开）、纯透明玻璃质感、胶囊选中态。
struct HomeDockView: View {
    @Binding var mode: HomeMode
    /// 是否显示「统计」标签（跟随原设置，"关闭阅读统计"时隐藏，保持功能一致）。
    let showsStats: Bool
    let onSearch: () -> Void
    /// 导入动作：展开态的「+」用原生 Menu 展示（带图标、锚定按钮、原生弹出动画）。
    let importActions: HomeImportActions
    /// 收缩态：由父层按页面滚动方向驱动——内容向上滑（往下看）收起，向下滑（往回看）展开。
    @Binding var shrunk: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        expand()
    }

    @AppStorage(HomeDockLayout.orderKey) private var orderRaw = HomeDockLayout.defaultOrderRaw
    @AppStorage(HomeDockLayout.displayModeKey) private var displayModeRaw = HomeDockDisplayMode.iconAndText.rawValue

    /// 当前要渲染的按键（顺序来自设置页；关闭统计时隐藏统计项）。
    private var items: [HomeDockItemID] {
        HomeDockLayout.visible(from: HomeDockLayout.decode(orderRaw), showsStats: showsStats)
    }

    private var displayMode: HomeDockDisplayMode {
        HomeDockDisplayMode(rawValue: displayModeRaw) ?? .iconAndText
    }

    var body: some View {
        HStack(spacing: 2) {
            if shrunk {
                // 收缩态只留圆形加号，点它展开。
                addButton
            } else {
                ForEach(items) { item in
                    switch item {
                    case .shelf:
                        dockTab(.shelf, title: item.title, page: .bookshelf)
                    case .discover:
                        dockTab(.discover, title: item.title, page: .discover)
                    case .stats:
                        dockTab(.stats, title: item.title, page: .stats)
                    case .search:
                        dockAction(.search, label: item.title, action: onSearch)
                    case .importBooks:
                        addButton
                    }
                }
            }
        }
        // 收缩态只留加号：44 圆钮 + 左右各 7 padding = 58，宽高相等 → 正圆。
        .padding(.horizontal, shrunk ? 7 : 10)
        .frame(height: shrunk ? 58 : 66)
        // 只裁剪内容；玻璃背景用全 App 统一的 appGlass（原生玻璃 / 按 iOS 版本兜底）。
        .clipShape(Capsule(style: .continuous))
        .appGlass(in: Capsule(style: .continuous))
        .animation(AppMotion.navigation(reduceMotion: reduceMotion), value: shrunk)
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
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
        } label: {
            Group {
                if displayMode == .iconOnly {
                    // 仅图标：每项 44pt 圆形热区。
                    Image(systemName: icon.systemImage)
                        .font(.system(size: 21, weight: selected ? .semibold : .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(selected ? HomeDockTokens.accent : HomeDockTokens.iconIdle)
                        .frame(width: 44, height: 44)
                } else {
                    // 图标在上、文字在下（纵向排列）。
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
                    .frame(minWidth: 56, minHeight: 54)
                }
            }
            .background {
                if selected {
                    // 选中态：极淡强调色胶囊 + 全 App 统一玻璃。
                    Capsule(style: .continuous)
                        .fill(HomeDockTokens.accentSoft)
                        .appGlass(in: Capsule(style: .continuous))
                        .padding(.horizontal, displayMode == .iconOnly ? 2 : 6)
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
        guard shrunk else { return }
        withAnimation(AppMotion.navigation(reduceMotion: reduceMotion)) { shrunk = false }
    }
}

/// 监听页面滚动方向并驱动 Dock 滑动收缩：
/// - 手指上滑（内容往下看）→ `onChange(true)`，Dock 收起成加号胶囊；
/// - 手指下滑（往回看）→ `onChange(false)`，Dock 展开。
/// 用 `simultaneousGesture` 挂在 ScrollView 上，不抢滚动本身的手势。
struct DockScrollCollapseModifier: ViewModifier {
    let onChange: (Bool) -> Void
    @State private var lastDirection = 0

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    let dy = value.translation.height
                    let direction = dy < -28 ? 1 : (dy > 28 ? -1 : 0)
                    guard direction != 0, direction != lastDirection else { return }
                    lastDirection = direction
                    onChange(direction == 1)
                }
                .onEnded { _ in lastDirection = 0 }
        )
    }
}

// MARK: - 样式 token

private enum HomeDockTokens {
    static let accent = Color(uiColor: UIColor(named: "AccentColor") ?? .systemRed)
    static let accentSoft = accent.opacity(0.13)
    static let iconIdle = Color.secondary.opacity(0.75)
    static let iconActive = Color.primary
    static let hairline = Color.primary.opacity(0.09)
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
                        // 纯系统原生液态玻璃：不叠手绘描边/投影，保留原生色散折射，
                        // 与「列表/精选」system segmented 质感一致。
                        .appGlass(in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
                .accessibilityLabel(actionLabel)
                .accessibilityIdentifier(actionIdentifier)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }
}
