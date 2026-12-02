# 三合一架构与联动协议（mac-light-suite）

本文档说明「寻光（FindFast）」「折页（TabExplorer）」「掠影（KuaiTu）」三个应用之间的通信契约、降级策略与无侵入实现细节。

## 1. 应用标识与安装位

| 应用 | 显示名 | Bundle ID | 默认安装路径 |
|---|---|---|---|
| 寻光 | 寻光 | `com.sheva.findfast` | `/Applications/寻光.app` |
| 折页 | 折页 | `com.sheva.tabexplorer` | `/Applications/折页.app` |
| 掠影 | 掠影 | `com.sheva.kuaitu` | `/Applications/掠影.app` |

三者各自独立编译打包、独立签名、独立保存状态，不共享进程、XPC 服务或数据库文件。

## 2. URL Scheme 协议：`tabexplorer://`

「折页」在 `apps/zheye/Resources/Info.plist` 中注册了 `CFBundleURLSchemes = ["tabexplorer"]`，支持以下两个动作：

### 2.1 打开目录：`open`

```text
tabexplorer://open?path=<percent-encoded-absolute-path>
```

- 语义：将目标目录在「折页」中打开。
- 标签页复用：若当前窗口已有标签页（含双栏左右窗格）正在显示同一标准路径（`standardizedFileURL`），直接切到该标签页/窗格并清空当前过滤词，不重复开新标签；否则在当前窗口新建标签页打开。
- 若传入的是文件路径而非目录，自动退化为打开其父目录并尝试选中该文件（与 `reveal` 一致）。

### 2.2 定位并高亮目标项：`reveal`

```text
tabexplorer://reveal?path=<percent-encoded-absolute-path>
```

- 语义：打开目标项所在的父目录，滚动到目标行并高亮选中（类似 Finder 的「在访达中显示」）。
- 隐藏文件兼容：若目标文件名（或其路径中的任意父组件）以 `.` 开头，「折页」自动开启当前窗格的「显示隐藏文件」，避免定位目标不可见。
- 包文件处理：对于 `.app`、`.bundle` 等 macOS Package 目录，`reveal` 定位到其父目录并选中该包本身，而不是钻进包内部。
- 冷启动安全：若「折页」尚未运行，系统通过 `NSApplicationDelegate.application(_:open:)` 在启动早期投递 URL。「折页」将早期到达的 URL 缓存在 `pendingExternalURLs`，待窗口与会话恢复完成后再消费，确保冷启动首次跳转同样精确高亮目标行。

### 2.3 解析实现位置

- 协议解析：`apps/zheye/Sources/ExplorerCore/ExternalOpenRequest.swift`
- 标签页复用：`apps/zheye/Sources/ExplorerCore/TabStripModel.swift`（`findTabShowing(directory:)`）
- 窗口与冷启动调度：`apps/zheye/Sources/TabExplorerApp/main.swift`、`WindowManager.swift`、`BrowserWindowController.swift`

## 3. 各方向联动与降级矩阵

| 触发场景 | 目标应用已安装时 | 目标应用未安装时（降级） |
|---|---|---|
| 寻光中对**文件夹**按 `Enter` / 双击 | 调用 `tabexplorer://open?path=...` 在折页打开 | 调用 `NSWorkspace.shared.open(url)` 由系统 Finder 打开 |
| 寻光中对**普通文件**按 `Enter` / 双击 | 直接调用 `NSWorkspace.shared.open(url)` 由系统默认应用打开（不绕道折页） | 同左 |
| 寻光中对**任意项**按 `⌘↩` 或右键「在折页中显示」 | 调用 `tabexplorer://reveal?path=...` 在折页父目录高亮选中 | 调用 `NSWorkspace.shared.activateFileViewerSelecting([url])` 在访达中显示 |
| 折页中对**支持的图片**按双击 / `Enter` / `Space` | 直接调用 `NSWorkspace.shared.open([url], withApplicationAt: lueyingURL)` 在掠影秒开 | 双击/`Enter` 回退系统默认应用；`Space` 在未安装或异步启动失败时均回退系统 QuickLook（`QLPreviewPanel`） |
| 折页中对图片右键「系统快速查看」 | 始终调用原生 `QLPreviewPanel` | 同左 |
| 掠影中右键「在折页中显示」 | 调用 `tabexplorer://reveal?path=...` 回到折页并高亮当前图片 | 菜单项按运行时探测自动隐藏（仍保留「在访达中显示」） |

应用探测逻辑同时检查 Bundle ID（`NSWorkspace.shared.urlForApplication(withBundleIdentifier:)`）与标准安装路径（`/Applications/折页.app`、`/Applications/掠影.app`），避免 LaunchServices 缓存偶发延迟。

## 4. 关键工程实现说明

### 4.1 折页：纯开放标准 OOXML 模板与动态模板

- `apps/zheye/Sources/ExplorerCore/OpenOfficeTemplates.swift` 内置完全按 ECMA-376 标准生成的极简空白 `.docx`（1,617 B）、`.xlsx`（1,976 B）、`.pptx`（4,534 B，16:9），使用标准 ZIP（Deflate）封装，不含任何第三方软件元数据或版权资产。
- `FileOperations.discoverDynamicTemplates()` 在运行时动态扫描：
  1. 若本机存在 `/Applications/Nutstore.app/Contents/Java/nutstore_client*.jar`，通过 `/usr/bin/unzip -p` 按需提取空白 `.nol` / `.ngm` / `.nbmx` 模板；
  2. 扫描 `~/Library/Application Support/TabExplorer/Templates/` 下的用户自定义文件。

### 4.2 折页：外部工具与免权限 CLI 启动

- GUI 工具按实际支持能力分流：
  - 支持标准 `open-file` 的应用（如 Antigravity、Codex、WorkBuddy）走 `NSWorkspace.shared.open(_:withApplicationAt:)`；
  - ZCode 通过官方深度链接 `zcode://workspace/open?path=...` 打开工作区；
  - DeepSeek Harness 以目录路径参数启动；
  - Kimi Work 对文件走 `open-file`，对目录激活应用窗口。
- 命令行工具（如 Claude Code 与 `external-tools.json` 中的 `cliPath`）不通过 AppleScript 控制 Terminal（避免触发 macOS 自动化权限弹窗），而是在临时目录生成 `0700` 权限、执行后自删的 `.command` 脚本，再交由 `Terminal.app` 打开。

### 4.3 折页：高并发新建文件与行内重命名状态机

- 列表行内重命名改用目标文件 `URL`（`editingURL`）而非可变行号索引，在每次重建列表或新建文件前先显式收敛活动中的 field editor；
- 重命名提交后与新建文件后的焦点进入统一延后到下一主线程 RunLoop 周期执行，并在读取 cell 前调用 `window.layoutIfNeeded()` 且使用 `makeIfNecessary: false`，杜绝 `NSTableView` 在 `reloadData()` 期间重入触发布局崩溃。

### 4.4 掠影：硬件方向键修饰键过滤

- macOS 实体键盘的 `←` / `→` / `↑` / `↓` 事件会在 `NSEvent.modifierFlags` 中携带 `.numericPad` 与 `.function` 标志位。
- 「掠影」仅按 `[.command, .option, .control, .shift]` 掩码判断修饰键，避免把实体方向键误判为组合键而丢弃，同时通过 `KUAITU_SELFTEST` 环境变量提供模拟硬件修饰键的自动回归校验。
