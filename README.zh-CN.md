# BoltClip

[English](README.md) | [简体中文](README.zh-CN.md)

**DouwanTech** 开源的极速离线 macOS 菜单栏剪贴板历史工具（MIT 协议）。

使用 Swift 6 + AppKit + SQLite + Apple Vision 从零构建——零第三方依赖、零网络请求、零统计上报。

## 核心特性

- **文本、图片与文件列表**：纯本地 SQLite 存储（`~/Library/Application Support/com.boltclip.app/`），图片以无损 PNG 保存。
- **离线图片 OCR 搜索**：调用系统原生 Vision 在本地识别图片中的简体中文、繁体中文和英文文字，直接按截图里的文字搜索历史。
- **键盘优先悬浮查看器（`⌥⌘C`）**：多关键词即时筛选、右侧实时预览、`⌘1`–`⌘9` 快贴、`fn⌫` 删除，以及 **`⌥↩` 逐字模拟输入**（适合不支持粘贴的锁屏密码框或远程桌面场景）。
- **隐私保护**：自动过滤密码管理器与 Concealed/Transient 敏感条目、支持按应用忽略、可选忽略通用剪贴板（其他 Apple 设备）、一键暂停记录与清除最近 5 分钟 / 15 分钟 / 全部历史。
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
| 直接输入 | 按文本、文件名、来源应用或图片 OCR 文字筛选 |
| `↑` / `↓` / `PgUp` / `PgDn` / `Home` / `End` | 移动选择 |
| `↩` | 粘贴到当前应用 |
| `⌥↩` | 逐字模拟输入到当前输入框（不走剪贴板） |
| `⌘1`–`⌘9` | 快速粘贴第 1–9 条 |
| `fn⌫` 或 `⌘⌫` | 删除选中条目 |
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
