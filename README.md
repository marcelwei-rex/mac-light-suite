# 光影三件套 · mac-light-suite

**从 Windows 换到 Mac，找文件、管文件、看图，还是熟悉的手感。**

只记得文件名，就用寻光搜；要在几个目录之间来回整理，就在折页里开标签、用双栏对照；想快速挑照片，按空格交给掠影，再用方向键翻图。看中哪一张，可以直接回到折页选中它，不必再找一遍。

适用于 macOS 14 或更新版本。三个应用都用 Swift 和 AppKit 编写，可以单独使用，不改变 Finder。[从源码安装](#快速开始) · [了解联动方式](#三合一联动工作流)

## 15 秒实机演示

**搜到文件夹 → 回车在折页打开 → 空格交给掠影 → 翻图 → 返回折页定位当前照片。**

![实机演示：寻光搜索文件夹、折页打开目录、掠影翻图并返回折页定位](docs/media/workflow.gif)

演示按实际操作拆成五步，使用自制样图；画面已隐藏个人路径、标签和书签。

## 三款应用怎么用

### 寻光 · FindFast

像 Everything 一样即时搜本地文件名，也提供 `ff` 命令行。搜到目录，按回车就能交给折页；普通文件仍由系统默认应用打开。[使用说明](apps/xunguang/README.md)

![寻光按文件名搜索，命中演示文件夹](docs/media/findfast.jpg)

### 折页 · TabExplorer

常用目录可以各开一个标签；分类整理时，把来源和目标目录分放左右两栏，不用来回切窗口。[使用说明](apps/zheye/README.md)

![折页顶部打开多个标签，左右两栏对照演示目录](docs/media/tabexplorer.jpg)

### 掠影 · KuaiTu

用方向键翻看同目录图片，支持缩放、旋转和查看 EXIF。需要整理当前图片时，在图片上右键选择「在折页中显示」。[使用说明](apps/lueying/README.md)

![掠影显示演示照片和同目录图片序号](docs/media/kuaitu.jpg)

## 设计原则

1. **零系统侵入**：不注入、不劫持系统原生 Finder，不需要辅助功能（Accessibility）或自动化（Automation / AppleEvents）权限。仅「寻光」为了扫描受保护目录建议授予一次「完全磁盘访问权限（Full Disk Access）」。
2. **原生与轻量**：纯 Swift + AppKit 实现，零第三方依赖，无 Electron/WebView 壳，编译只需要 macOS Command Line Tools 或 Xcode。
3. **可组合，也可单用**：通过 URL Scheme（`tabexplorer://`）和 LaunchServices 协作，不需要额外的常驻守护进程或共享数据库。没有安装配套应用时，相关操作回退到 Finder、系统快速查看或默认应用。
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
- Swift 6.0 或更高版本。打开「终端」运行 `swift --version` 检查。若尚未安装编译工具，运行 `xcode-select --install`，按提示安装 Apple 的 [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/)；不需要下载完整的 Xcode。装完再检查 Swift 版本；如果低于 6.0，请更新编译工具后再继续。
- 目前只提供源码，没有预编译安装包，也没有经过 Apple 公证的构建产物。

### 安装

```bash
git clone https://github.com/marcelwei-rex/mac-light-suite.git
cd mac-light-suite
make install
```

`make install` 会编译并安装三款应用到 `/Applications`，普通试用不需要自己配置证书。首次需要从头编译，请等终端显示安装完成。如已有旧版，先退出应用并备份，再覆盖安装。

### 卸载

先退出应用，再从访达的「应用程序」把不再使用的应用移到废纸篓。书签、设置和索引不会自动删除。如果不再使用寻光的命令行，可另外移除安装时创建的 `~/.local/bin/ff` 和 `~/.local/bin/findfast` 符号链接。

### 测试与构建

```bash
# 运行全部单元测试（寻光 28 项 + 折页 13 项）
make test

# 仅编译并签名全部三个 .app（产出位于 apps/*/dist/*.app，不改动 /Applications）
make app

# 也可以按需单独编译或安装某一个应用
make app-xunguang      # 或 make install-xunguang
make app-zheye         # 或 make install-zheye
make app-lueying       # 或 make install-lueying

# 开源发布前隐私与合规自检
make audit

# 清理编译产物
make clean
```

### 进阶：为重复构建保留签名身份

默认情况下，构建脚本按以下顺序选择签名身份：

1. 环境变量 `CODESIGN_IDENTITY`（推荐自行指定，例如 `CODESIGN_IDENTITY="My Local Signing" make install`）；
2. 若本机钥匙串已存在自签名证书 `FindFast Local Signing`，则自动复用；
3. 否则使用 ad-hoc 签名（`--sign -`）。

ad-hoc 签名的版本在重新构建并覆盖安装后，macOS 可能要求重新授予「寻光」的完全磁盘访问权限。经常自行构建时，可用 `CODESIGN_IDENTITY` 复用同一个本地代码签名身份。通过本机或 CI 的签名检查，不等于通过 Apple 公证或 Gatekeeper 的分发检查。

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
