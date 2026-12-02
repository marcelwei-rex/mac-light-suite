# Codex 独立验收检查单（mac-light-suite）

本文档用于在将 `mac-light-suite` 推送到公开 GitHub 仓库之前，由独立验收者（如 Codex）执行端到端的源码审计、干净构建、单元测试与三合一联动验真。

> 工具链提示：如果当前 shell 处于 Rosetta/x86_64 兼容层且 `/usr/bin/make` 或 `/usr/bin/git` 触发 `libxcrun` 架构报错，请直接使用 `/Library/Developer/CommandLineTools/usr/bin/make` 和 `/Library/Developer/CommandLineTools/usr/bin/git`。

---

## 阶段 1：隐私、版权与仓库卫生审计

执行仓库自带扫描脚本，并进行人工抽检：

```bash
cd <repo-root>
bash scripts/audit-open-source.sh
bash scripts/audit-open-source.sh --selftest
```

验收判据：
- [ ] 脚本输出 `AUDIT PASSED` 且退出码为 `0`；`--selftest` 拦截 `scripts/` 路径样本与中文用户名路径样本后输出 `AUDIT SELFTEST PASSED`。
- [ ] 人工核对 `apps/zheye/Sources/ExplorerCore/OpenOfficeTemplates.swift`：确认仅包含纯 ECMA-376 极简 OOXML 数据，不含任何商业软件（WPS/Microsoft/Nutstore）资产或作者元数据。
- [ ] 人工核对 `apps/zheye/Sources/TabExplorerApp/AppState.swift` 与 `apps/zheye/Sources/ExplorerCore/BookmarkStore.swift`：确认无个人路径、私人书签或私有应用硬编码；外部工具均采用运行时探测或 `external-tools.json` 扩展。
- [ ] 人工核对 `apps/xunguang/`、`apps/lueying/`、根目录 `README.md` 与 `LICENSE`：确认无私人目录路径、Token/密钥、调试截图或多余过程文档。
- [ ] 确认 `.gitignore` 正确忽略 `.build/`、`build/`、`dist/`、`*.app/`、`.DS_Store`、`*.sqlite`。

---

## 阶段 2：从零干净构建与单元测试

```bash
cd <repo-root>
make clean
make test
make app
```

验收判据：
- [ ] `FindFastTests` 全部通过（预期 `PASS 28 / FAIL 0`），无 Swift 6 并发或未用变量警告（`FSWatcher.swift:85` 已知有意保留的 macOS 13 RunLoop 弃用警告除外），且无 `bootstrap error` / SQLite I/O 报错日志。
- [ ] `TabExplorerTests` 全部通过（预期 `13 passed, 0 failed`，含掠影未安装与异步启动失败两种回退测试），无 Swift 编译警告。
- [ ] 三个 `.app` 产物均生成且签名校验通过（`codesign --verify --deep --strict` 返回 0）：
  - `apps/xunguang/dist/寻光.app`（且包含 `Contents/MacOS/ff`）
  - `apps/zheye/dist/折页.app`
  - `apps/lueying/dist/掠影.app`
- [ ] 检查三个 `Info.plist`：
  - `apps/xunguang/dist/寻光.app/Contents/Info.plist`：`CFBundleIdentifier == com.sheva.findfast`
  - `apps/zheye/dist/折页.app/Contents/Info.plist`：`CFBundleIdentifier == com.sheva.tabexplorer` 且注册 `tabexplorer` URL Scheme
  - `apps/lueying/dist/掠影.app/Contents/Info.plist`：`CFBundleIdentifier == com.sheva.kuaitu`

---

## 阶段 3：纯 OOXML 模板与掠影按键回归验证

### 3.1 OOXML 模板结构验证

在临时目录使用 `TabExplorerTests` 或直接检查 `OpenOfficeTemplates` 生成的 `.docx` / `.xlsx` / `.pptx`：
- [ ] 三个文件均为合法 ZIP（`unzip -t` 退出码 0），包含 `[Content_Types].xml`、`_rels/.rels` 及各自核心 XML。
- [ ] 若本机装有 LibreOffice（`/Applications/LibreOffice.app/Contents/MacOS/soffice`），`--headless --convert-to pdf` 对三者均返回退出码 0。

### 3.2 掠影硬件方向键与基础动作自动化自检

创建包含至少 3 张 PNG 图片的临时目录，运行 Monorepo 编译出的 `掠影.app` 自检：

```bash
TMP_IMG_DIR=$(mktemp -d /tmp/lueying-accept.XXXXXX)
cp apps/lueying/Resources/AppIcon_1024.png "$TMP_IMG_DIR/01.png"
cp apps/lueying/Resources/AppIcon_1024.png "$TMP_IMG_DIR/02.png"
cp apps/lueying/Resources/AppIcon_1024.png "$TMP_IMG_DIR/03.png"
KUAITU_SELFTEST="right,right,left,next,prev,zin,zout,fit,rot,fliph,info,checker,pin" \
  apps/lueying/dist/掠影.app/Contents/MacOS/KuaiTu "$TMP_IMG_DIR/01.png" 2>&1
rm -rf "$TMP_IMG_DIR"
```

验收判据：
- [ ] `right` / `left`（带 `[.numericPad, .function]` 硬件方向键修饰位）正确驱动翻图（`1/3 → 2/3 → 3/3 → 2/3`）。
- [ ] 缩放、旋转、翻转、信息浮层、棋盘格、置顶等全部自检步骤均正常结束，无崩溃或异常日志。

---

## 阶段 4：代码级联动与边界审查

人工走查以下核心路径，确认逻辑严谨且降级安全：

1. **寻光 → 折页**（`apps/xunguang/Sources/FindFastApp/FileOpener.swift`）
   - [ ] 仅对目录（非包）在 `Enter` 时走 `tabexplorer://open?path=...`；普通文件仍直接由系统默认应用打开。
   - [ ] `⌘↩`（`reveal`）优先走 `tabexplorer://reveal?path=...`，未安装折页时回退 `NSWorkspace.shared.activateFileViewerSelecting`。
2. **折页 URL Scheme 与冷启动**（`apps/zheye/Sources/ExplorerCore/ExternalOpenRequest.swift`、`BrowserWindowController.swift`、`main.swift`）
   - [ ] 兼容中文路径、空格、隐藏文件（自动开 `showHidden`）、`.app` 包（定位父目录选中包本身）。
   - [ ] 冷启动 `pendingExternalURLs` 在窗口就绪后被正确消费且清空。
   - [ ] 复用已有同目录标签页时，同步清空旧搜索过滤词并聚焦选中目标行。
3. **折页 ↔ 掠影**（`apps/zheye/Sources/TabExplorerApp/AppState.swift`、`FilePaneViewController.swift`、`BrowserWindowController.swift`；`apps/lueying/src/main.swift`）
   - [ ] 折页对支持图片的双击 / `Enter` / `Space` 优先用掠影打开；未安装掠影时优雅回退默认应用或系统 QuickLook。
   - [ ] 掠影右键「在折页中显示」通过 `tabexplorer://reveal?path=...` 传回当前图片完整路径；未安装折页时不显示该菜单项。
4. **折页高并发新建文件防崩溃**（`apps/zheye/Sources/TabExplorerApp/FilePaneViewController.swift`）
   - [ ] 行内重命名绑定 `editingURL` 而非行号；`reloadDirectory` / 新建文件前先收敛旧编辑态；新建后的行内重命名延后调度且仅用 `makeIfNecessary: false`。
5. **跨机可移植性**（根目录与各子目录 `Makefile`、`scripts/*.sh`、`apps/lueying/build.sh`）
   - [ ] 在没有 `FindFast Local Signing` 证书、或只有 Xcode（无 CLT 目录）的其他 Mac 上也能通过 `make test && make app` 正常编译与 ad-hoc 签名。

---

## 验收结论模板

```markdown
### Codex 验收结论

- 验收时间：YYYY-MM-DD HH:MM
- 仓库路径：<repo-root>
- 结论：PASS / CONDITIONAL PASS / FAIL

#### 必查项结果
1. 开源隐私与版权审计：PASS / FAIL（附输出摘要）
2. 干净构建与单元测试：PASS / FAIL（FindFastTests xx/xx，TabExplorerTests xx/xx，3 个 .app 签名状态）
3. OOXML 模板与掠影自检：PASS / FAIL
4. 代码走查与可移植性：PASS / FAIL

#### 发现的问题（如有）
- [严重级别 P0/P1/P2] 文件:行号 — 问题描述与修复建议

#### 发布建议
- 是否可直接 `git commit` 并推送至公开 GitHub 仓库：是 / 否
```
