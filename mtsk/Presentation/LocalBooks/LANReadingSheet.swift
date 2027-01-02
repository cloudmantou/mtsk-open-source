import SwiftUI
import CoreImage.CIFilterBuiltins
#if canImport(UIKit)
import UIKit
#endif

struct LANReadingSheet: View {
    @ObservedObject private var service: LANReadingService
    private let premiumGate: PremiumGate
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var copiedToken = UUID()
    @State private var opdsCopied = false
    @State private var opdsCopiedToken = UUID()
    @State private var pluginCopied = false
    @State private var pluginCopiedToken = UUID()
    @State private var previousIdleTimer: Bool?
    @State private var hostInput = ""
    @State private var portInput = ""
    @State private var alertMessage: String?
    @State private var refreshHint: String?
    @State private var refreshHintToken = UUID()
    @State private var paywallFeature: PremiumFeature?
    @State private var entitlementTask: Task<Void, Never>?
    @State private var showGuideSheet = false
    @State private var expandsNetworkSettings = false
    private static let qrContext = CIContext()

    @MainActor
    init(container: DependencyContainer) {
        _service = ObservedObject(wrappedValue: container.lanReadingService)
        self.premiumGate = container.premiumGate
    }

    private var destructiveText: Color {
        AppSkinLayout.active.listSurface.isInk ? InkPaper.danger : .red
    }

    private var shareBinding: Binding<Bool> {
        Binding(get: { service.isSharing }, set: { enabled in
            if enabled {
                requestStartSharing()
            } else {
                entitlementTask?.cancel()
                entitlementTask = nil
                service.setSharingEnabled(false)
            }
        })
    }

    var body: some View {
        content
            .navigationTitle("局域网阅读")
            .navigationBarTitleDisplayMode(.inline)
            .hidesNavigationBarCompat(false)
            .immersiveNavigationBarCompat()
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showGuideSheet = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .accessibilityLabel("使用说明与电纸书接入")
                    .accessibilityIdentifier("lanReading.guideButton")
                }
            }
            .sheet(isPresented: $showGuideSheet) {
                guideSheet
            }
            .overlay(alignment: .top) {
                if let hint = refreshHint {
                    Text(hint)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AppPalette.hudBackground))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.16), lineWidth: 0.5))
                        .padding(.horizontal, 32)
                        .padding(.top, 16)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("lanReading.refreshHint")
                }
            }
            .animation(.easeInOut(duration: 0.2), value: refreshHint)
            .task {
            if !premiumGate.allows(.lanReading) {
                service.stop()
                dismiss()
                return
            }
            if service.isSharing { setScreenAwake(true) }
            await service.prepare()
            syncConnectionInputs()
        }
        .onDisappear {
            entitlementTask?.cancel()
            entitlementTask = nil
            restoreIdleTimer()
        }
        .onReceive(premiumGate.accessChanges(for: .lanReading)) { allowed in
            guard !allowed else { return }
            service.stop()
            dismiss()
        }
        .premiumPaywallSheet(feature: $paywallFeature) { unlocked in
            if unlocked == .lanReading {
                service.setSharingEnabled(true)
            }
        }
        .onChangeCompat(of: service.isSharing) { sharing in
            if sharing { setScreenAwake(true) }
            else {
                restoreIdleTimer()
                copiedToken = UUID()
                opdsCopiedToken = UUID()
                pluginCopiedToken = UUID()
                copied = false
                opdsCopied = false
                pluginCopied = false
            }
        }
        .onChangeCompat(of: service.serverState) { state in
            if case .failed(let message) = state { alertMessage = message }
        }
        .onChangeCompat(of: service.errorMessage) { message in
            if let message, !message.isEmpty { alertMessage = message }
        }
        .alert("局域网阅读", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("知道了", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var content: some View {
        List {
            serviceSwitchSection.inkListRowSurface()
            connectionSection.inkListRowSurface()
            if let message = service.errorMessage, !message.isEmpty {
                Section {
                    Text(message).font(.subheadline).foregroundStyle(destructiveText)
                }
                .inkListRowSurface()
            }
            sharedScopeSection.inkListRowSurface()
            if service.isSharing {
                visitsSection.inkListRowSurface()
            }
            connectionSettingsSection.inkListRowSurface()
        }
        .listStyle(.insetGrouped)
        .appSettingsSurface()
    }

    private var serviceSwitchSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: service.isSharing ? "wifi" : "wifi.slash")
                    .font(.system(size: 19))
                    .foregroundStyle(service.isSharing ? Color.green : InkPaper.secondaryText)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("局域网服务")
                    Text(service.isSharing ? "已开启 · 同一 Wi‑Fi 可访问" : "已关闭 · 开启后共享所选书架")
                        .font(.footnote).foregroundStyle(InkPaper.secondaryText)
                }
                Spacer(minLength: 0)
                Toggle("局域网阅读", isOn: shareBinding)
                    .labelsHidden()
                    .disabled(service.loading)
                    .accessibilityLabel("开启或关闭局域网阅读")
                    .accessibilityIdentifier("lanReading.enabled")
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private var connectionSection: some View {
        Section {
            if service.isSharing {
                switch service.serverState {
                case .running(_, let url):
                    VStack(spacing: 14) {
                        statusHeader
                        if let image = qrImage(url) {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 154, height: 154)
                                .padding(10)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(InkPaper.separator, lineWidth: 0.6))
                                .accessibilityLabel("连接地址二维码")
                                .accessibilityHint("电脑浏览器扫码，或点按下方地址复制")
                        }
                        Button {
                            copyToPasteboard(url, announcement: "已复制局域网地址", copied: $copied, token: $copiedToken)
                        } label: {
                            VStack(spacing: 6) {
                                Text(url)
                                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(XiangseStyle.accent)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity)
                                Label(copied ? "已复制地址" : "轻点地址复制", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(copied ? .green : XiangseStyle.accent)
                            }
                            .padding(13)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(InkPaper.fieldFill)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(InkPaper.separator, lineWidth: 0.6))
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("局域网地址 \(url)，轻点复制")
                        .accessibilityIdentifier("lanReading.address")
                        if let notice = service.serviceNotice {
                            Label(notice, systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 4)

                    Button {
                        showGuideSheet = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "book.closed")
                                .font(.system(size: 16))
                                .foregroundStyle(XiangseStyle.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("电纸书接入与使用说明")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(InkPaper.primaryText)
                                Text("KOReader 插件、OPDS 目录与后台说明")
                                    .font(.caption)
                                    .foregroundStyle(InkPaper.secondaryText)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(InkPaper.secondaryText.opacity(0.7))
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lanReading.guideRow")
                default:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在启动局域网服务…").font(.subheadline).foregroundStyle(InkPaper.secondaryText)
                    }
                    .padding(.vertical, 6)
                }
            } else if case .failed = service.serverState {
                VStack(alignment: .leading, spacing: 10) {
                    Label("未能开启共享", systemImage: "wifi.exclamationmark")
                        .font(.headline).foregroundStyle(destructiveText)
                    Text("请检查网络连接或下方「地址与端口」设置。")
                        .font(.subheadline).foregroundStyle(InkPaper.secondaryText)
                    Button("重新开启") { requestStartSharing() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("共享已关闭", systemImage: "wifi.slash")
                        .font(.headline).foregroundStyle(InkPaper.secondaryText)
                    Text("打开上方开关即可在同一 Wi‑Fi 下的电脑或电纸书继续阅读。")
                        .font(.subheadline).foregroundStyle(InkPaper.secondaryText)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi").font(.system(size: 20)).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("局域网服务已就绪").font(.headline)
                Text("已选 \(service.selectedShelfIDs.count) 个书架 · \(service.sharedCount) 本书可阅读").font(.footnote).foregroundStyle(InkPaper.secondaryText)
            }
            Spacer(minLength: 0)
        }
    }

    private var sharedScopeSection: some View {
        Section {
            if service.shareShelves.isEmpty {
                Text(service.loading ? "正在读取书架…" : "书架暂无可共享的分组。")
                    .font(.subheadline).foregroundStyle(InkPaper.secondaryText)
            } else {
                ForEach(service.shareShelves) { shelf in
                    let selected = service.selectedShelfIDs.contains(shelf.id)
                    Button { toggleShelf(shelf) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 21))
                                .foregroundStyle(selected ? XiangseStyle.accent : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(shelf.name)
                                    .foregroundStyle(InkPaper.primaryText).lineLimit(1)
                                Text(shelfSubtitle(shelf))
                                    .font(.footnote).foregroundStyle(InkPaper.secondaryText)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(shelf.name)，\(selected ? "已勾选" : "未勾选")")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if let saved = service.lastSaved {
                Text("上次保存阅读进度：\(saved.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote).foregroundStyle(InkPaper.secondaryText)
            }
        } header: {
            Text("共享书架").foregroundStyle(InkPaper.secondaryText)
        } footer: {
            Text("修改书架范围后，请在其他设备刷新页面或目录。")
                .foregroundStyle(InkPaper.secondaryText)
        }
    }

    private func shelfSubtitle(_ shelf: LANShareShelf) -> String {
        if shelf.count == 0, shelf.opdsCount == 0 { return "暂无可共享的书籍" }
        if shelf.count == shelf.opdsCount { return "\(shelf.count) 本可共享" }
        return "阅读 \(shelf.count) 本 · OPDS \(shelf.opdsCount) 本"
    }

    private func toggleShelf(_ shelf: LANShareShelf) {
        let wasSharing = service.isSharing
        if let error = service.setShelf(shelf.id, enabled: !service.selectedShelfIDs.contains(shelf.id)) {
            alertMessage = error
            return
        }
        if wasSharing { showRefreshHint("共享书架已更新，请在其他设备上刷新页面") }
    }

    private var visitsSection: some View {
        Section {
            if service.visits.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(InkPaper.secondaryText)
                    Text("等待设备连接，打开上方地址即可进入书架")
                        .font(.subheadline).foregroundStyle(InkPaper.secondaryText)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(service.visits) { visit in
                    HStack(spacing: 12) {
                        Image(systemName: "laptopcomputer").foregroundStyle(XiangseStyle.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(visit.name)
                            Text("最近访问 \(visit.lastSeen.formatted(date: .omitted, time: .shortened))" + (visit.saves > 0 ? " · 保存进度 \(visit.saves) 次" : ""))
                                .font(.footnote).foregroundStyle(InkPaper.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        } header: {
            Text("访问记录").foregroundStyle(InkPaper.secondaryText)
        }
    }

    private var networkSummaryLabel: String {
        if let customHost = service.customHost, let customPort = service.customPort {
            return "\(customHost):\(customPort)"
        }
        if let customHost = service.customHost {
            return "\(customHost):\(service.preferredPort)"
        }
        if let customPort = service.customPort {
            return "自定义端口 \(customPort)"
        }
        return "自动 · \(service.preferredPort)"
    }

    private var connectionSettingsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $expandsNetworkSettings) {
                connectionField("局域网地址", placeholder: "自动选择", text: $hostInput,
                    keyboard: .numbersAndPunctuation, identifier: "lanReading.hostField")
                connectionField("端口", placeholder: String(LANReadingService.defaultPort), text: $portInput,
                    keyboard: .numberPad, identifier: "lanReading.portField")
                if !service.addresses.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本机可用地址").font(.footnote).foregroundStyle(InkPaper.secondaryText)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(service.addresses, id: \.self) { address in
                                    Button {
                                        hostInput = address
                                    } label: {
                                        Text(address)
                                            .font(.system(.footnote, design: .monospaced).weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(hostInput == address ? XiangseStyle.accent.opacity(0.14) : InkPaper.fieldFill))
                                            .overlay(Capsule().strokeBorder(hostInput == address ? XiangseStyle.accent : Color.clear, lineWidth: 1))
                                            .foregroundStyle(hostInput == address ? XiangseStyle.accent : InkPaper.primaryText)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 1)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Button("应用并重启") { applyConnection() }
                        .buttonStyle(.borderedProminent)
                        .disabled(service.loading)
                        .accessibilityIdentifier("lanReading.applyConnection")
                    Button("恢复自动") { resetConnectionToAuto() }
                        .buttonStyle(.bordered)
                        .disabled(service.loading || (service.customHost == nil && service.customPort == nil))
                }
                .padding(.vertical, 2)
                Text("留空表示自动，端口范围 1024–65535。")
                    .font(.caption)
                    .foregroundStyle(InkPaper.secondaryText)
            } label: {
                HStack(spacing: 10) {
                    Text("地址与端口")
                        .foregroundStyle(InkPaper.primaryText)
                    Spacer(minLength: 8)
                    Text(networkSummaryLabel)
                        .font(.footnote)
                        .foregroundStyle(InkPaper.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    private var guideSheet: some View {
        CompatibleNavigationRoot {
            List {
                if service.isSharing, case .running(_, let url) = service.serverState {
                    Section {
                        let pluginAddress = service.koreaderPluginURL
                            ?? LANReadingService.koreaderPluginURL(for: url)
                            ?? (url + LANHTTP.koreaderPluginPath)
                        secondaryAddressButton(
                            title: "KOReader 流式同步插件（推荐）",
                            address: pluginAddress,
                            icon: "arrow.triangle.2.circlepath.circle",
                            copied: pluginCopied,
                            accessibilityLabel: "KOReader 流式同步插件下载地址 \(pluginAddress)，轻点复制",
                            identifier: "lanReading.koreaderPluginAddress"
                        ) {
                            copyToPasteboard(pluginAddress, announcement: "已复制 KOReader 流式同步插件下载地址", copied: $pluginCopied, token: $pluginCopiedToken)
                        }
                        let opdsAddress = service.opdsURL ?? LANReadingService.opdsURL(for: url) ?? (url + "/opds")
                        secondaryAddressButton(
                            title: "OPDS 离线目录（免插件只读下载）",
                            address: opdsAddress,
                            icon: "books.vertical",
                            copied: opdsCopied,
                            accessibilityLabel: "OPDS 目录地址 \(opdsAddress)，轻点复制",
                            identifier: "lanReading.opdsAddress"
                        ) {
                            copyToPasteboard(opdsAddress, announcement: "已复制 OPDS 目录地址", copied: $opdsCopied, token: $opdsCopiedToken)
                        }
                    } header: {
                        Text("电纸书扩展地址").foregroundStyle(InkPaper.secondaryText)
                    } footer: {
                        Text("KOReader 装好插件后，只需在插件内填入局域网主地址即可使用，后续可在插件菜单内免线一键更新。")
                            .foregroundStyle(InkPaper.secondaryText)
                    }
                    .inkListRowSurface()
                }

                Section {
                    guideRow(
                        icon: "globe",
                        title: "电脑 / 平板网页阅读",
                        detail: "同一 Wi‑Fi 下，浏览器扫码或输入主地址即可直接看书并双向同步进度（支持文字与漫画）。"
                    )
                    guideRow(
                        icon: "book.closed",
                        title: "KOReader 流式同步插件（Kindle / Kobo / 安卓墨水屏）",
                        detail: "首次下载 hjmy.koplugin.zip，解压至 koreader/plugins/（确保路径为 plugins/hjmy.koplugin/main.lua，勿多套一层文件夹）并重启 KOReader；在「工具（扳手）→ 红笺墨语」填入主地址即可免全本下载即开即读、滑动窗口预缓存、在线书换源与双向同步进度。"
                    )
                    guideRow(
                        icon: "books.vertical",
                        title: "OPDS 免插件离线下载",
                        detail: "在支持 OPDS 的阅读器中填入 OPDS 地址，可直接离线下载本地 EPUB/TXT/PDF 原件及在线书已缓存章节（打包为 EPUB，只读不同步进度）。"
                    )
                } header: {
                    Text("接入方式").foregroundStyle(InkPaper.secondaryText)
                }
                .inkListRowSurface()

                Section {
                    guideRow(
                        icon: "clock.arrow.circlepath",
                        title: "后台保活与亮屏",
                        detail: "退出「局域网阅读」页回到红笺其他页面会继续服务；切到后台或锁屏后，受 iOS 限制仅能短暂保活约 30 秒，挂起期间无法拉新章。建议在 KOReader 预先缓存多章后安心锁屏，或保持红笺在前台。"
                    )
                    guideRow(
                        icon: "doc.text",
                        title: "支持范围",
                        detail: "支持本地 TXT、文字重排 EPUB 与在线文字书（网页另支持漫画）；听书与视频暂不开放。书架跟随手机端分组设置，彻底退出 App 时自动停服。"
                    )
                    guideRow(
                        icon: "lock.shield",
                        title: "局域网安全提示",
                        detail: "普通 HTTP 未加密，同一 Wi‑Fi 下任意设备访问地址即可读写共享书架与进度，请仅在可信私人 Wi‑Fi 中开启。"
                    )
                } header: {
                    Text("使用须知").foregroundStyle(InkPaper.secondaryText)
                }
                .inkListRowSurface()
            }
            .listStyle(.insetGrouped)
            .appSettingsSurface()
            .navigationTitle("使用说明与电纸书接入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showGuideSheet = false
                    }
                }
            }
        }
    }

    private func guideRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(XiangseStyle.accent)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(InkPaper.primaryText)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(InkPaper.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }

    private func connectionField(_ label: String, placeholder: String, text: Binding<String>,
                                 keyboard: UIKeyboardType, identifier: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.subheadline).foregroundStyle(InkPaper.secondaryText).frame(width: 88, alignment: .leading)
            TextField(placeholder, text: text)
                .font(.system(.body, design: .monospaced))
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
        }
    }

    private func applyConnection() {
        let wasSharing = service.isSharing
        if let error = service.applyConnection(host: hostInput, portText: portInput) {
            alertMessage = error
            return
        }
        finishConnectionChange(wasSharing: wasSharing,
            hint: "地址或端口已更新，请在其他设备上刷新页面或使用新地址访问")
    }

    private func resetConnectionToAuto() {
        let wasSharing = service.isSharing
        service.resetConnection()
        finishConnectionChange(wasSharing: wasSharing,
            hint: "已恢复自动地址和端口，请在其他设备上刷新页面或使用新地址访问")
    }

    private func finishConnectionChange(wasSharing: Bool, hint: String) {
        syncConnectionInputs()
        if wasSharing { showRefreshHint(hint) } else { alertMessage = nil }
    }

    private func showRefreshHint(_ text: String) {
        let token = UUID()
        refreshHintToken = token
        refreshHint = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if refreshHintToken == token { refreshHint = nil }
        }
    }

    private func syncConnectionInputs() {
        hostInput = service.preferredHost
        portInput = String(service.preferredPort)
    }

    private func secondaryAddressButton(
        title: String,
        address: String,
        icon: String,
        copied: Bool,
        accessibilityLabel: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: copied ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(copied ? .green : XiangseStyle.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(InkPaper.primaryText)
                    Text(address)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(XiangseStyle.accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(copied ? "已复制" : "复制")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(copied ? .green : InkPaper.secondaryText)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(identifier)
    }

    private func copyToPasteboard(
        _ value: String,
        announcement: String,
        copied: Binding<Bool>,
        token: Binding<UUID>
    ) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        UIAccessibility.post(notification: .announcement, argument: announcement)
        #endif
        let currentToken = UUID()
        token.wrappedValue = currentToken
        copied.wrappedValue = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if token.wrappedValue == currentToken { copied.wrappedValue = false }
        }
    }

    private func requestStartSharing() {
        entitlementTask?.cancel()
        if premiumGate.allows(.lanReading) {
            service.setSharingEnabled(true)
            return
        }
        if premiumGate.resolvedAccess(to: .lanReading) == false {
            paywallFeature = .lanReading
            return
        }
        entitlementTask = Task { @MainActor in
            defer { entitlementTask = nil }
            do {
                try await premiumGate.requireResolved(.lanReading)
                service.setSharingEnabled(true)
            } catch is CancellationError {
                return
            } catch let required as PremiumRequiredError {
                paywallFeature = required.feature
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func setScreenAwake(_ awake: Bool) {
        #if canImport(UIKit)
        if awake {
            if previousIdleTimer == nil { previousIdleTimer = UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled = true
        } else { restoreIdleTimer() }
        #endif
    }

    private func restoreIdleTimer() {
        #if canImport(UIKit)
        if let previous = previousIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = previous
            previousIdleTimer = nil
        }
        #endif
    }

    private func qrImage(_ value: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        guard let cg = Self.qrContext.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
