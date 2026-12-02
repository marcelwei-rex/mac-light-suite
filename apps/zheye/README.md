# 折页（TabExplorer）

零系统侵入的 macOS 原生 Swift + AppKit 文件管理器：Chrome 顶部常显标签栏 + Windows 资源管理器操作手感 + 单/双栏对照。不修改原生 Finder，不需要辅助功能或自动化权限。

## 核心功能

- **Chrome 顶部常显标签栏**
  - 单标签也始终显示标签栏；紧跟在最后一个标签右侧的 `+` 按钮点击即复制当前目录开新标签。
  - 支持水平拖动重排、垂直拖出成独立窗口、拖入另一窗口标签栏合并、中键关闭。
  - 快捷键：`⌘T` 新标签、`⌘W` 关闭当前标签、`⌘⇧T` 恢复刚关闭的标签、`⌘1~⌘8` 切对应标签、`⌘9` 跳末标签、`⌃⇥` / `⌃⇧⇥` 或 `⌥⌘←` / `⌥⌘→` 左右切换、`⌘N` 新建独立窗口。
- **顶部地址栏 + 横排书签栏**
  - 点击面包屑跳转各级目录；点击空白处或按 `⌘L` 编辑路径，支持粘贴直达与 `Tab` 补全。
  - `⌘D` 一键收藏当前目录到书签栏；`⌘⇧B` 显隐书签栏；支持左键打开、`⌘` 点击或中键新标签打开、拖入文件夹收藏。
- **单栏 / 左右双栏对照**
  - `⌘\`（或 `⌥⌘2`）切换双栏，`Tab` 在左右窗格间切焦点，支持跨栏直接拖拽移动（按住 `⌥` 复制）。
- **Windows 资源管理器手感**
  - 文件夹永远置顶；`Enter` 进入文件夹 / 打开文件；`F2` 行内重命名（仅选中主文件名不含扩展名）；`Backspace` 回上级目录；`⌘⌫` / `Delete` 移到废纸篓。
  - `⌘X` / `⌘C` / `⌘V` 真剪切移动 / 复制粘贴（自动递增命名防覆盖）；`⌥⌘C` 复制完整路径。
- **新建文件模板（纯开放标准 + 动态扩展）**
  - 内置 13 种开放标准模板：Word（`.docx`）、Excel（`.xlsx`）、PPT（`.pptx`）、Markdown（`.md`）、纯文本（`.txt`）、Mermaid 图表（`.mmd`）、OPML 思维导图（`.opml`）、CSV（`.csv`，带 UTF-8 BOM）、HTML（`.html`）、JSON（`.json`）、YAML（`.yaml`）、Python（`.py`）、Shell（`.sh`）。
  - 支持用户自定义模板目录 `~/Library/Application Support/TabExplorer/Templates/`。
  - 若本机已安装坚果云客户端（`/Applications/Nutstore.app`），运行时自动识别并提取空白 `.nol` / `.ngm` / `.nbmx` 模板。
- **外部工具与 AI Agent 一键打开**
  - 动态探测本机已安装的终端、常用编辑器及 AI Agent（Antigravity、Codex、DeepSeek Harness、Kimi Work、ZCode、WorkBuddy、Claude Code），支持通过 `~/Library/Application Support/TabExplorer/external-tools.json` 自定义扩充。
- **三合一联动与预览快搜**
  - 注册 `tabexplorer://open?path=...` 与 `tabexplorer://reveal?path=...`，接收来自「寻光」与「掠影」的跳转，支持同目录标签复用、冷启动高亮、自动显示隐藏文件。
  - 对支持的图片按双击 / `Enter` / `Space` 优先交由「掠影」秒开（未安装自动回退默认应用或原生 QuickLook）；右键菜单保留「系统快速查看」。
  - `⌘F` 当前目录零延迟筛选；`⌘⇧F` 切换 Spotlight 全盘快搜。

## 构建与安装

在仓库根目录可直接运行 `make test-zheye`、`make app-zheye`、`make install-zheye`，或在本目录执行：

```bash
make test      # 运行 ExplorerCore 13 项单元测试
make app       # 编译 Release 并签名打包 dist/折页.app
make install   # 安装到 /Applications/折页.app 并启动
```
