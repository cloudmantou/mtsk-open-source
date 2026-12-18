# 本地构建方案（mtsk / 红笺）

> 结论先说：**当前这台 Mac 不能直接本地编译本项目**，卡在 macOS 版本 + 缺 Xcode。
> 但这个卡点是可以解的，且有两条路。

---

## 一、现状实测（2026-12-18 于本机核实）

| 项 | 实测值 | 依据 |
|---|---|---|
| 系统 | macOS 13.7.8 (Ventura) | `sw_vers` |
| 芯片 / 内存 | Apple M1 / 8 GB | `uname -m`、`sysctl hw.memsize` |
| 磁盘可用 | 84 GB | `df -h /` |
| Xcode | **无**，只有 CommandLineTools | `xcode-select -p` → `/Library/Developer/CommandLineTools` |
| Swift | 5.8.1（CLT 自带） | `swiftc --version` |
| 项目部署目标 | iOS 15.0 | `Config/*.xcconfig`、`project.pbxproj` |
| 工程格式 | `objectVersion = 77`，`LastUpgradeCheck = 2700` | `mtsk.xcodeproj/project.pbxproj` |
| CI 用 Xcode | 27.2（`runs-on: xcode-27`） | `.github/workflows/build-ipa.yml` |

### 为什么"装个 Xcode"就完事——不行

项目用到了 **iOS 26 专属 API**，共 3 处调用点：

| 文件 | API |
|---|---|
| `mtsk/Presentation/DesignSystem/AppGlass.swift:67,69` | `glassEffect(.regular.tint(…).interactive(…), in: shape)` |
| `mtsk/App/RootView.swift:3341` | `scrollEdgeEffectHidden(true, for: .top)` |
| `mtsk/Presentation/Shared/NavigationBackGesture.swift:433` | `navigation.interactiveContentPopGestureRecognizer` |

关键事实（已用探针编译验证）：

> **`#available(iOS 26.0, *)` 包裹并不能让新 API 在旧 SDK 上编译通过。**
> 在 macOS 13.3 SDK 上编译 `if #available(iOS 26.0, *) { Text("x").glassEffect(.regular, in: .capsule) }`，
> 报错 `value of type 'Text' has no member 'glassEffect'`。
> 原因：Swift 的 `if #available` 只在**符号已存在**时才有意义；符号不存在就是编译错误，不是运行时跳过。

而版本要求是硬性的：

| Xcode | 最低 macOS | 能否装在本机 |
|---|---|---|
| 15.4 | Ventura 13.5 ✅ | 能，但 **无 iOS 26 SDK**，编译必挂 |
| 16.4 | Sequoia 15.3 | ✗ |
| 26.x | **Sequoia 15.6** | ✗ |
| 27.x | **Tahoe 26.6** | ✗ |

→ **装 Xcode 15.4 也没用**，符号缺失 + `objectVersion = 77` 打不开工程。
→ 要本地编译，**必须先把 macOS 升到 Tahoe 26.6+ 或 Sequoia 15.6+**。

---

## 二、路线 A：升级 macOS + 装 Xcode（真正本地构建）

### 步骤

1. **备份 / 确认可回退**
   - 确认 Time Machine 有备份，或至少确认系统卷可回退（Ventura → Tahoe 可在"通用设置 → 储存空间"里回退到 Ventura）。
   - 关闭所有 App，插电。

2. **升级 macOS**（本机 `softwareupdate` 已能看到完整安装包，无需 App Store）
   ```bash
   # 查看可选项
   softwareupdate --list-full-installers

   # 装 macOS Tahoe 26.7.4（Xcode 27.2 需要 26.6+，满足）
   softwareupdate --fetch-full-installer --installer-package "macOS Tahoe 26.7.4,17.9GB" --verbose
   # 或更省事：直接双击「软件更新」里的 macOS 26.7.4 安装包
   ```
   ⚠️ 安装包 17–18 GB，磁盘要留够；升级过程会重启数次。
   ⚠️ 8 GB 内存的 M1 跑 Tahoe 26 会比 Ventura 略吃力，但可接受。

3. **装 Xcode 27.2**（与 CI 完全一致，SDK 一致最省心）
   - 从 developer.apple.com/download/all 下载 `Xcode_27.2.xip`（约 15 GB）
   - 或用 `xcodes` CLI（Homebrew）：
     ```bash
     brew install xcodes
     xcodes install 27.2
     xcodes select 27.2
     ```
   - 解压后 `sudo xcode-select -s /Applications/Xcode_27.2.app/Contents/Developer`
   - 首次打开需 `sudo xcodebuild -runFirstLaunch`

4. **装模拟器 runtime**（只跑 UI 测试才需要）
   ```bash
   xcodebuild -downloadPlatform iOS
   ```
   约 12 GB。

5. **本地出包**（Unsigned IPA，和 CI 产物一致）
   ```bash
   cd mtsk-work
   xcodebuild -project mtsk.xcodeproj -scheme mtsk \
     -configuration Release \
     -destination 'generic/platform=iOS' \
     -archivePath "$TMPDIR/mtsk.xcarchive" \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
     archive

   mkdir -p "$TMPDIR/ipa/Payload"
   cp -R "$TMPDIR/mtsk.xcarchive/Products/Applications/mtsk.app" "$TMPDIR/ipa/Payload/"
   (cd "$TMPDIR/ipa" && zip -qry "$TMPDIR/mtsk-unsigned.ipa" Payload)
   ```

6. **本地跑测试 / 连真机**
   ```bash
   # 单元测试
   xcodebuild test -project mtsk.xcodeproj -scheme mtsk \
     -destination 'platform=iOS Simulator,name=iPhone 16' \
     -only-testing:mtskTests

   # 真机调试（需 DEVELOPMENT_TEAM = W5DCNSYG76 的账号权限）
   xcodebuild -project mtsk.xcodeproj -scheme mtsk \
     -destination 'platform=iOS,name=<你的iPhone>' \
     -allowProvisioningUpdates
   ```

### 磁盘预算

| 项 | 大小 |
|---|---|
| macOS 安装包（可装完即删） | ~18 GB |
| Xcode 27.2 解压后 | ~45 GB |
| iOS Simulator runtime | ~12 GB |
| SPM 依赖缓存（DTCoreText / SwiftSoup / sherpa-onnx） | ~5 GB |
| **合计** | **~62 GB（当前可用 84 GB，够但不宽裕）** |

装完可删安装包回收 18 GB。

---

## 三、路线 B：留在 Ventura，用 CI 出包 + 本地静态检查（当前已在用）

不升级系统，成本为零，代价是每个包要走一次 CI（实测排队 + 编译约 10–15 分钟）。

### 本地静态检查（已落地，替代"编译一下看看"）

```bash
cd mtsk-work
python3 tools/local_static_check.py
```

做两件事：

1. **全量语法检查**（661 个 Swift 文件，约 0.5 秒）
   `xcrun swiftc -frontend -parse`，会按本机 Swift 版本过滤掉"新语法不被旧编译器支持"的假阳性
   （本机 5.8 会对 `if let x {` 简写、`nonisolated(unsafe)`、`let x = if …` 报 36 条假错误，
   这些在 CI 的 Swift 6.4 下完全合法）。

2. **成员初始化参数顺序检查**（约 2 秒，扫 1735 处调用）
   Swift 的 memberwise init **严格按属性声明顺序**生成参数，顺序错位会在编译期报
   `incorrect argument labels in call`。本项目已因此让 CI 连挂三次
   （`HomeDockView` 的 `expandSignal` 位置）。纯 parse 抓不到，必须单独查。

   脚本已验证：能精确报出 `mtsk/App/RootView.swift:1178` 的 `HomeDockView` 顺序错误，
   且在正确代码上零误报。

### 建议：把它接进 CI 前置

在 workflow 的 Archive 步骤**之前**加一个本地静态检查 job，秒级失败，
不用等 10 分钟 Archive 才发现参数顺序写错。

---

## 四、两条路线怎么选

| | 路线 A（升级 + 本地 Xcode） | 路线 B（CI + 静态检查） |
|---|---|---|
| 迭代速度 | 秒级，本地断点调试 | 每包 10–15 分钟 CI |
| 能调试 UI | ✅ 模拟器 + 真机断点 | ❌ |
| 成本 | 系统升级不可逆 + 62 GB 磁盘 | 零 |
| 8 GB 内存压力 | ⚠️ Xcode 27 + 模拟器较吃力 | 无 |

**建议**：先跑路线 B 的静态检查把当前包出来验证效果；如果后续要做 UI 精细调试，
再决定是否升级系统走路线 A。

---

## 五、附：CI 现状备注

- `build-test-ipa.yml` 的 `ui-test` job 失败原因**不是编译错误**，是
  `Unable to find a device matching the provided destination specifier` ——
  `iPhone SE (3rd generation)` 这个模拟器在新版 Xcode 里已不存在。
  该 job 挂了不影响出包（`build` job 独立出 IPA）。
