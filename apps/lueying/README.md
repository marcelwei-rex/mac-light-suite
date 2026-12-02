# 掠影（KuaiTu）

与「寻光」「折页」成套的 macOS 极速轻量看图工具：双击秒开，方向键翻遍整个文件夹。默认安装位置 `/Applications/掠影.app`（Bundle ID：`com.sheva.kuaitu`）。

## 快捷键

| 操作 | 按键 |
| --- | --- |
| 上一张 / 下一张 | `↑` `←` `PageUp` / `↓` `→` `PageDown`（或点击左右悬浮箭头） |
| 第一张 / 最后一张 | `Home` / `End` |
| 放大 / 缩小 | `⌘=` / `⌘+` / `⌘-`、鼠标滚轮、触控板双指捏合 |
| 适应窗口 / 1:1 物理像素 | `⌘0` / `⌘1`，或双击图片来回切换 |
| 向右 / 向左旋转 | `R` / `⇧R`（默认仅改显示；按 `⌘S` 写回保存） |
| 水平 / 垂直翻转 | `H` / `V`（按 `⌘S` 写回保存） |
| 复制当前图片 / 复制路径 | `⌘C` / `⌥⌘C` |
| 移到废纸篓 / 撤销删除 | `Delete` / `⌘Z`（从废纸篓原位找回） |
| 透明棋盘格背景 | `B` |
| 窗口置顶 | `P` |
| 照片信息 / EXIF 浮层 | `I` |
| 切换排序（文件名 / 修改时间） | `S` |
| 显示 / 隐藏底部缩略图 | `⌘T` |
| 在访达中显示 / 在折页中显示 | `⌘⌥R` / 右键菜单（通过 `tabexplorer://reveal` 高亮当前图片） |
| 全屏 | `F` / `F11` / `⌃⌘F` |
| 打开文件或文件夹 | `⌘O` |
| 关闭窗口（关掉即退出） | `Esc` / `⌘W` |

## 支持的格式

`jpg` / `jpeg` / `jpe` / `jfif` / `png` / `heic` / `heif` / `webp` / `gif` / `bmp` / `tif` / `tiff` / `avif` / `svg` / `ico` / `icns` / 相机 RAW（`dng` / `cr2` / `cr3` / `nef` / `arw` / `orf` / `rw2` / `raf`）。

## 构建、安装与自动化自检

在仓库根目录可直接运行 `make app-lueying` / `make install-lueying`，或在本目录执行：

```bash
./build.sh --no-install   # 仅构建并签名 dist/掠影.app
./build.sh                # 构建并安装到 /Applications/掠影.app

# 自动化按键与交互回归自检（覆盖硬件方向键修饰位）
KUAITU_SELFTEST="right,right,left,next,prev,rot,fliph,zin,zout,fit,dblzoom,info,checker,pin" \
  dist/掠影.app/Contents/MacOS/KuaiTu /path/to/folder/01.png 2>&1
```
