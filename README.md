# mac-light-suite（光影三件套）

一套面向 macOS 14+（Apple Silicon / Intel）的原生 Swift + AppKit 轻量桌面效率工具，包含三个独立但无缝联动的应用：

| 应用 | 目录 | 定位 | 独立使用时 | 联合使用时 |
|---|---|---|---|---|
| **寻光（FindFast）** | `apps/xunguang` | Everything 风格本地文件名即时搜索 + `ff` 命令行 | 回车打开文件/目录，`⌘↩` 在访达中定位 | 搜到文件夹直接回车在「折页」新标签打开；搜到文件按 `⌘↩` 在「折页」父目录高亮选中；普通文件仍走系统默认应用 |
| **折页（TabExplorer）** | `apps/zheye` | Chrome 顶部常显标签栏 + 双栏对照 + Windows 资源管理器手感的文件管理器 | 替代日常高频目录切换、双栏整理、新建模板与外部工具打开 | 接收 `tabexplorer://open` 与 `tabexplorer://reveal` 跳转并复用同目录标签；图片按双击 / `Enter` / `Space` 直接交由「掠影」看图 |
| **掠影（KuaiTu）** | `apps/lueying` | 双击秒开、方向键翻遍整个文件夹的极速轻量看图器 | 独立看图、缩放旋转、删图撤回、EXIF 查看 | 右键「在折页中显示」通过 `tabexplorer://reveal` 跳回「折页」并高亮当前图片 |

## 设计原则

1. **零系统侵入**：不注入、不劫持系统原生 Finder，不需要辅助功能（Accessibility）或自动化（Automation / AppleEvents）权限。仅「寻光」为了扫描受保护目录建议授予一次「完全磁盘访问权限（Full Disk Access）」。
2. **原生与轻量**：纯 Swift + AppKit 实现，零第三方依赖，无 Electron/WebView 壳，编译只需要 macOS Command Line Tools 或 Xcode。
3. **松耦合联动、独立可降级**：三个应用通过 URL Scheme（`tabexplorer://`）和 LaunchServices 探测协作，没有任何后台常驻守护进程或共享数据库。任意卸载其中一两个，其余应用都会自动回退到系统 Finder、QuickLook 或默认看图软件，不报错、不卡死。
4. **公开版保持纯净，本机习惯可扩展**：不内嵌任何商业软件专有模板或个人路径，办公文档新建模板全部基于开放标准 ECMA-376 OOXML 极简生成；本机已安装软件或自定义配置通过运行时探测与本地配置目录扩展。

## 三合一联动工作流

```text
寻光 (FindFast)
  ├─ 文件夹 Enter / 双击 ──────────────▶ 折页 (TabExplorer)  [tabexplorer://open]
  ├─ 任意项 ⌘↩ / 右键定位 ─────────────▶ 折页 (TabExplorer)  [tabexplorer://reveal]
  └─ 普通文件 Enter / 双击 ────────────▶ 系统默认应用（PDF / Word / 编辑器等）

折页 (TabExplorer)
  ├─ 图片 双击 / Enter / Space ────────▶ 掠影 (KuaiTu)
  └─ 图片 右键「系统快速查看」 ─────────▶ 系统 QuickLook (QLPreviewPanel)

掠影 (KuaiTu)
  ├─ 右键「在折页中显示」 ──────────────▶ 折页 (TabExplorer)  [tabexplorer://reveal]
  └─ ⌘⌥R / 右键「在访达中显示」 ────────▶ 系统访达 (Finder)
```

详细协议与降级策略见 [docs/architecture.md](docs/architecture.md)。

## 快速开始

### 环境要求

- macOS 14.0 或更高版本
- Xcode Command Line Tools（Swift 6.0+）

### 测试与构建

```bash
# 运行全部单元测试（寻光 28 项 + 折页 13 项）
make test

# 仅编译并签名全部三个 .app（产出位于 apps/*/dist/*.app，不改动 /Applications）
make app

# 编译并安装全部三个应用到 /Applications/
make install

# 也可以按需单独编译或安装某一个应用
make app-xunguang      # 或 make install-xunguang
make app-zheye         # 或 make install-zheye
make app-lueying       # 或 make install-lueying

# 开源发布前隐私与合规自检
make audit

# 清理编译产物
make clean
```

### 代码签名说明

默认情况下，构建脚本按以下顺序选择签名身份：

1. 环境变量 `CODESIGN_IDENTITY`（推荐自行指定，例如 `CODESIGN_IDENTITY="My Local Signing" make install`）；
2. 若本机钥匙串已存在自签名证书 `FindFast Local Signing`，则自动复用；
3. 否则使用 ad-hoc 签名（`--sign -`）。

建议为自己创建一个本地自签名代码签名证书（钥匙串访问 → 证书助理 → 创建证书 → 证书类型选「代码签名」），配合 `CODESIGN_IDENTITY` 使用。这样可以确保「寻光」在重新编译覆盖安装后仍保留「完全磁盘访问权限」，不必每次重装重新勾选。

### 首次运行权限提示

- **寻光**：首次启动会索引 `~`、`/Applications` 与 `/Volumes/*`。如需覆盖桌面、文稿、下载等受 macOS TCC 保护的目录，在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选「寻光」并重启。
- **折页 / 掠影**：无需额外系统隐私权限；若希望把「掠影」设为图片默认打开方式，可在任意图片上「显示简介 → 打开方式 → 掠影 → 全部更改」。

## 本地扩展与自定义（折页）

公开仓库不包含个人书签、私人路径或第三方专有文档模板。你可以按需在本机配置以下两项，升级或重新编译代码不会覆盖它们：

### 1. 自定义「新建文件」模板

「折页」内置 13 种开放标准模板（`.docx`、`.xlsx`、`.pptx`、`.md`、`.txt`、`.mmd`、`.opml`、`.csv`、`.html`、`.json`、`.yaml`、`.py`、`.sh`）。你还可以：

- 将任意自定义空白模板文件放入 `~/Library/Application Support/TabExplorer/Templates/`（例如 `周报.docx`、`笔记.md`），「新建文件」菜单会自动按文件名动态识别；
- 若本机已安装坚果云客户端（`/Applications/Nutstore.app`），「折页」会在运行时自动提取空白大纲笔记（`.nol`）、流程图（`.ngm`）与思维导图（`.nbmx`）模板；未安装则自动隐藏，仓库中不附带任何第三方模板文件。

### 2. 自定义「在外部工具中打开」

「折页」默认动态探测本机已安装的终端、常用编辑器及 AI Agent 客户端（Antigravity、Codex、DeepSeek Harness、Kimi Work、ZCode、WorkBuddy、Claude Code），未安装的工具不会出现在菜单中。

如需添加其他 GUI 应用或命令行工具，创建 `~/Library/Application Support/TabExplorer/external-tools.json`：

```json
[
  {
    "name": "My Custom IDE",
    "appPath": "/Applications/MyIDE.app"
  },
  {
    "name": "My CLI Agent",
    "cliPath": "~/.local/bin/my-agent",
    "iconPath": "/Applications/MyAgent.app"
  }
]
```

- 填写 `appPath` 时，直接通过 macOS `NSWorkspace` 打开选中文件或当前目录；
- 填写 `cliPath` 时，通过临时 `.command` 脚本在系统终端进入目标目录并启动对应命令行程序（免 AppleEvents 自动化权限弹窗）。

## 仓库结构

```text
mac-light-suite/
├── Makefile                  # 顶层统一测试、构建、安装、自检入口
├── LICENSE                   # MIT License
├── README.md
├── apps/
│   ├── xunguang/             # 寻光（FindFast）：索引引擎、GUI、ff CLI 与 28 项测试
│   ├── zheye/                # 折页（TabExplorer）：ExplorerCore、AppKit 界面与 13 项测试
│   └── lueying/              # 掠影（KuaiTu）：极速看图器与自动化按键自检
├── docs/
│   ├── architecture.md       # 三合一联动协议、降级规则与架构说明
│   └── CODEX_ACCEPTANCE.md   # 独立验收检查单
└── scripts/
    └── audit-open-source.sh  # 隐私路径、商业模板与大文件合规扫描脚本
```

## 子应用文档

- [寻光（FindFast）说明](apps/xunguang/README.md)
- [折页（TabExplorer）说明](apps/zheye/README.md)
- [掠影（KuaiTu）说明](apps/lueying/README.md)

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
