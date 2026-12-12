# BoltClip

[English](README.md) | [简体中文](README.zh-CN.md)

**DouwanTech** 开源的极速离线 macOS 菜单栏剪贴板历史工具（MIT 协议）。

使用 Swift 6 + AppKit + SQLite + Apple Vision 从零构建——零第三方依赖、零网络请求、零统计上报。

## 核心特性

- **文本、图片与文件列表**：纯本地 SQLite 存储（`~/Library/Application Support/com.boltclip.app/`）。PNG、JPEG、HEIC 原样保存；TIFF 只有逐像素校验无损后才转存为 PNG，否则保留 TIFF。
- **聪明的捕获规则**：照片、微信等把图片以自家存储里的文件形式复制时按图片保存；访达复制的是文件列表；带格式的文字优先于 Excel / Numbers 附带的截图；纯空白文字不记录；切换 App 后 1 秒内发现的复制记在原来的 App 上。
- **离线图片 OCR 搜索**：调用系统原生 Vision 在本地识别图片中的简体中文、繁体中文和英文文字（后台从新到旧逐张识别），直接按截图里的文字搜索历史。
- **键盘优先悬浮查看器（`⌥⌘C`）**：不抢当前 App 的焦点，回车直接粘贴进去；搜索不分大小写、重音和全角半角，多个关键词需同时命中；整个历史可分页滚动浏览，`⌘1`–`⌘9` 粘贴屏幕上的第 n 行，每行显示来源 App 图标。
- **`⌥↩` 逐字输入**：按当前键盘布局逐个按键打出单行文字（最多 1000 个字符），不经过剪贴板，适合屏幕共享里远端 Mac 锁屏密码框这类不接受粘贴的地方。
- **按目标 App 调整粘贴格式**：文件列表粘贴到终端是完整路径，粘贴到代码编辑器是文件名，其余 App 是真正的文件；⌘V 按当前键盘布局里 V 的位置发送给目标 App。
- **隐私保护**：始终跳过 Transient 和密码管理器条目，默认跳过 Concealed 条目，支持按 App 忽略；来自其他 Apple 设备的文字图片与文件列表可分别忽略；暂停记录（重启后保持）以及清除最近 5 分钟 / 15 分钟 / 全部历史。
- **导入 Alfred**：首次启动时在后台导入 Alfred 的剪贴板历史（只读；中途退出下次启动接着导入）。
- **原生通用二进制**：支持 Apple Silicon 与 Intel（`arm64` + `x86_64`），macOS 14.0+，Developer ID 签名并通过 Apple 公证。

## 安装

### Homebrew（推荐）

```sh
brew install --cask douwantech/tap/boltclip
```

### 手动下载

从 [GitHub Releases](https://github.com/douwantech/boltclip/releases) 下载 `BoltClip-<版本>.dmg`，打开后将 **BoltClip.app** 拖入「应用程序」。

## 快捷键

| 快捷键 | 作用 |
|---|---|
| `⌥⌘C` | 打开 / 关闭查看器（可在设置中自定义） |
| 直接输入 | 按文字、文件路径、图片 OCR 文字、来源 App 或列表标题（`Image`、`File`、`1592x650`）筛选 |
| `↑` / `↓` / `PgUp` / `PgDn` / `Home` / `End` | 移动选择 |
| `↩` 或双击 | 粘贴到当前应用 |
| `⌥↩` | 按键逐字输入选中的单行文字（当前布局打不出的字符会提示音） |
| `⌘1`–`⌘9` | 粘贴屏幕上第 1–9 行 |
| `fn⌫`（`⌦`） | 删除选中条目 |
| `Esc` | 关闭查看器 |
| `⌘,` | 打开设置 |

> 如果菜单栏图标被刘海屏挡住，在「应用程序」中双击 **BoltClip** 即可直接打开设置窗口。

## 构建与测试

```sh
swift test
./scripts/build-app.sh --install
```

## 更多 DouwanTech 工具

所有工具共用同一个 Homebrew Tap（`douwantech/tap`）：

- **[BoltDisplay](https://boltdisplay.com/)** — 让闲置 Mac 秒变 5K 有线副屏与工作室外设（`brew install --cask douwantech/tap/boltdisplay`）
- **[ship](https://github.com/douwantech/ship)** — iOS / macOS 上架与公证命令行工具（`brew install douwantech/tap/ship`）

## 许可证

[MIT](LICENSE) © 2026 DouwanTech
