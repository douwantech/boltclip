# BoltClip

[English](README.md) | [简体中文](README.zh-CN.md)

Fast, offline macOS menu bar clipboard history manager by **DouwanTech** (MIT License).

Built cleanly from scratch in Swift 6 + AppKit + SQLite + Apple Vision — zero external dependencies, zero network requests, zero telemetry.

## Features

- **Text, Images, and Files**: Keeps clipboard history in a local SQLite database (`~/Library/Application Support/com.boltclip.app/`) with lossless PNG image storage.
- **Offline Image OCR Search**: Recognizes Simplified Chinese, Traditional Chinese, and English text inside copied images locally using macOS Vision so you can search screenshots by their text.
- **Keyboard-First Floating Viewer (`⌥⌘C`)**: Instant multi-token filtering, live preview, `⌘1`–`⌘9` quick paste, `fn⌫` delete, and `⌥↩` keystroke-by-keystroke typing (for lock screens or remote desktop inputs that block paste).
- **Privacy Controls**: Ignores concealed / password-manager entries (`org.nspasteboard.ConcealedType` and configurable ignored apps), optional Universal Clipboard filtering, pause recording, and quick-clear (last 5 min / 15 min / all).
- **Universal Binary**: Native `arm64` + `x86_64`, macOS 14.0+ (Sonoma or later), Developer ID signed and Apple notarized.

## Install

### Homebrew (Recommended)

```sh
brew install --cask douwantech/tap/boltclip
```

### Direct Download

Download `BoltClip-<version>.dmg` from [GitHub Releases](https://github.com/douwantech/boltclip/releases), open it, and drag **BoltClip.app** into **Applications**.

## Shortcuts

| Shortcut | Action |
|---|---|
| `⌥⌘C` | Toggle viewer (customizable in Settings) |
| Type | Filter history across text, filenames, source app, and image OCR text |
| `↑` / `↓` / `PgUp` / `PgDn` / `Home` / `End` | Navigate entries |
| `↩` | Paste selected item into the active app |
| `⌥↩` | Type selected text keystroke-by-keystroke without using the pasteboard |
| `⌘1`–`⌘9` | Quick paste item 1–9 |
| `fn⌫` or `⌘⌫` | Delete selected item |
| `Esc` | Close viewer |
| `⌘,` | Open Settings |

> If your menu bar icon is hidden behind a MacBook notch, double-clicking **BoltClip** in `/Applications` opens Settings directly.

## Build & Test

```sh
swift test
./scripts/build-app.sh --install
```

## More from DouwanTech

All tools share the same Homebrew tap (`douwantech/tap`):

- **[BoltDisplay](https://boltdisplay.com/)** — Turn an idle Mac into a 5K wired external display and studio peripheral (`brew install --cask douwantech/tap/boltdisplay`)
- **[ship](https://github.com/douwantech/ship)** — iOS & macOS release and notarization CLI built on `asc` (`brew install douwantech/tap/ship`)

## License

[MIT](LICENSE) © 2026 DouwanTech
