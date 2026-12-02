# 寻光（FindFast）

macOS 上的 Everything 风格文件名即时搜索：自建索引、边打边出、覆盖隐藏文件，Dock 常驻，另带 `ff` 命令行；安装「折页（TabExplorer）」后自动联动。

## 核心功能

- **极速索引与增量更新**：索引 `~`、`/Applications`、`/Volumes/*` 本地卷；支持 mmap 快照秒级冷启动与 FSEvents 实时增量。
- **高效查询语法**：空格分词 AND、`"短语"`、`ext:pdf,png`、`size:>10mb`、`dm:today`、`-排除`、`path:`、`-path:`、结尾 `/` 仅限目录。
- **结果排序**：完全相等 > 前缀 > 子串，再按名称长度、修改时间、id 稳定决胜。
- **与「折页」联动（未安装自动降级 Finder）**：
  - 搜到**文件夹**按 `Enter` / 双击：通过 `tabexplorer://open?path=...` 在「折页」新标签打开（复用已有同目录标签）；未安装折页时回退 Finder。
  - 搜到**普通文件**按 `Enter` / 双击：直接走系统默认应用打开。
  - 搜到**任意项**按 `⌘↩`：通过 `tabexplorer://reveal?path=...` 在「折页」打开父目录并高亮选中目标；右键菜单仍保留「在访达中显示」。
  - `⌘C` 复制完整路径，`⌘⌥C` 复制文件名。
- **`ff` 命令行**：支持 `--limit`、`--json`、`-0`、`-e <ext>`、`-d <days>`、`--bench`。

## 构建与安装

在仓库根目录可直接运行 `make test-xunguang`、`make app-xunguang`、`make install-xunguang`，或在本目录执行：

```bash
make test                  # 28 项单元测试（自带测试框架，不依赖 XCTest）
make app                   # 产出 dist/寻光.app（内置 ff CLI）并签名
make install               # 安装到 /Applications/寻光.app 并软链 ~/.local/bin/ff
```

首次启动会在 `~/Library/Application Support/com.sheva.findfast/` 创建索引库并开始扫描。

### 完全磁盘访问权限（FDA）

macOS TCC 不允许应用自行授权，需要手动在系统设置授予一次「完全磁盘访问权限」以覆盖桌面、文稿、下载等受保护目录：

1. 点击主窗口左下角「未获得完全磁盘访问权限 · 点此授权」（或菜单「寻光 → 完全磁盘访问权限…」）；
2. 在系统设置中勾选「寻光」，然后重启应用。

如通过 `CODESIGN_IDENTITY="你的本地代码签名证书"` 签名，后续重新构建并覆盖安装时，macOS 会保持该授权有效，无需重复勾选。

## 命令行示例

```bash
ff "报告"                 # 子串匹配，输出绝对路径
ff -e pdf -d 7 预算       # 最近 7 天的 pdf
ff "*.swift" -0 | xargs -0 ls -l
ff --bench                # 在当前索引上测快照构建与查询延迟
```

## 实测参考（Apple Silicon / APFS SSD）

| 指标 | 实测 |
|---|---|
| 条目数 | 4.19M |
| 冷启动到可搜 | **0.60s**（mmap 快照 + FSEvents 续传） |
| 全量扫描（首次/手动重建） | 85–100s（单事务批量写） |
| 查询 p50 / p95 | 84ms / 174ms |
| 常驻内存 | ~210MB |
