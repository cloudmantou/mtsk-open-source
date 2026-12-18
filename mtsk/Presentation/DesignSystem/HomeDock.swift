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
    static let modeKey = "ui.homeDock.mode"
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
/// 支持久置自动收缩、果冻玻璃质感、胶囊选中态。
struct HomeDockView: View {
    @Binding var mode: HomeMode
    /// 是否显示「统计」标签（跟随原设置，"关闭阅读统计"时隐藏，保持功能一致）。
    let showsStats: Bool
    let onSearch: () -> Void
    let onAdd: () -> Void
    /// 外部交互信号（屏幕任意触摸/滚动时由父层递增），收到即展开，避免只能点小加号展开。
    @Binding var expandSignal: Int

    @State private var shrunk = false
    @State private var idleWork: DispatchWorkItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var idleInterval: TimeInterval { 5 }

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
        .frame(maxWidth: shrunk ? 66 : .infinity, alignment: shrunk ? .trailing : .center)
        .animation(AppMotion.navigation(reduceMotion: reduceMotion), value: shrunk)
        .onAppear { resetIdle() }
        .onDisappear { idleWork?.cancel() }
        // 屏幕任意位置触摸/滚动时父层递增信号，这里展开并重新计时。
        .onDockChange(of: expandSignal) { _ in resetIdle() }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0).onEnded { _ in resetIdle() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.dock")
    }

    /// 加号用系统 SF Symbol 的纯「+」，不再叠 AI 图标自带的圆圈，避免双圈偏心。
    private var addButton: some View {
        Button {
            if shrunk { expand() }
            onAdd()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(HomeDockTokens.accent))
                .contentShape(Circle())
        }
        .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
        .shadow(color: HomeDockTokens.accent.opacity(0.3), radius: 6, y: 3)
        .accessibilityLabel(String(localized: "添加"))
        .accessibilityIdentifier("home.dock.add")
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
                    Capsule(style: .continuous)
                        .fill(HomeDockTokens.accentSoft)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.7)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 2)
                        )
                        .transition(.scale.combined(with: .opacity))
                }
            }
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

/// 与 AppGlass 一致：超薄材质 + 半透明白 + 0.8pt 白色渐变描边；关闭时用实色兜底。
private struct HomeDockGlassBackground: View {
    @AppStorage(LiquidGlassSettings.modeKey) private var glassModeRaw = LiquidGlassSettings.defaultMode.rawValue

    private var glassEnabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: glassModeRaw))
    }

    var body: some View {
        ZStack {
            if glassEnabled {
                Capsule(style: .continuous).fill(.ultraThinMaterial)
                Capsule(style: .continuous).fill(Color.white.opacity(0.42))
            } else {
                Capsule(style: .continuous).fill(HomeDockTokens.solidFallback)
            }
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.65), Color.white.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.8
                )
        }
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

/// 新界面下替代原顶栏：左侧大标题 + 副标题，右侧独立玻璃菜单钮；不铺整条毛玻璃，不遮挡内容。
struct HomeDockHeader: View {
    let title: String
    let onOpenMenu: () -> Void
    @AppStorage(LiquidGlassSettings.modeKey) private var glassModeRaw = LiquidGlassSettings.defaultMode.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glassEnabled: Bool {
        LiquidGlassSettings.isEnabled(mode: LiquidGlassSettings.mode(fromRaw: glassModeRaw))
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(HomeDockTokens.iconActive)
                Text("晚上好，接着读吧")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onOpenMenu) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(HomeDockTokens.iconActive)
                    .frame(width: 42, height: 42)
                    .background {
                        Circle().fill(glassEnabled ? Color.white.opacity(0.42) : HomeDockTokens.solidFallback)
                        if glassEnabled {
                            Circle().fill(.ultraThinMaterial)
                        }
                        Circle().strokeBorder(Color.white.opacity(0.62), lineWidth: 0.8)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(HomeDockPressStyle(reduceMotion: reduceMotion))
            .shadow(color: .black.opacity(0.10), radius: 7, y: 3)
            .accessibilityLabel(String(localized: "打开菜单"))
            .accessibilityIdentifier("root.drawer.button")
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }
}

// MARK: - iOS 15 兼容的 onChange

private extension View {
    @ViewBuilder
    func onDockChange<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value) { newValue in action(newValue) }
        }
    }
}
