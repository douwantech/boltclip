# BoltClip

[English](README.md) | [简体中文](README.zh-CN.md)

Fast, offline macOS menu bar clipboard history manager by **DouwanTech** (MIT License).

Built cleanly from scratch in Swift 6 + AppKit + SQLite + Apple Vision — zero external dependencies, zero network requests, zero telemetry.

## Features

- **Text, Images, and Files**: Keeps clipboard history in a local SQLite database (`~/Library/Application Support/com.boltclip.app/`). PNG, JPEG and HEIC are stored byte-for-byte; TIFF becomes PNG only after a pixel-exact check, otherwise it stays TIFF.
- **Smart capture**: Images that Photos or WeChat copy as a file in their own storage are kept as images; a Finder copy stays a file list; rich text beats the picture Excel or Numbers puts beside it; whitespace-only text is ignored. A copy noticed within 1 s of an app switch is credited to the app it came from.
- **Offline Image OCR Search**: Recognizes Simplified Chinese, Traditional Chinese, and English text inside copied images locally using macOS Vision (newest images first, in the background) so you can search screenshots by their text.
- **Keyboard-First Floating Viewer (`⌥⌘C`)**: It never takes focus from the app you are in, so ↩ pastes straight into it. Search ignores case, accents and full/half width; every word must match. The whole history scrolls in pages, `⌘1`–`⌘9` paste the rows on screen, and rows show the source app's icon.
- **`⌥↩` type-out**: Types single-line text (up to 1,000 characters) key by key with the current keyboard layout, never touching the clipboard. Use it for fields that refuse paste, such as a remote Mac's lock screen in Screen Sharing.
- **Paste formats per app**: File lists paste as full paths into terminals, as file names into code editors, and as real files everywhere else. ⌘V is sent to the target app on the key your layout uses for V.
- **Privacy Controls**: Skips transient and password-manager entries always, concealed entries by default, and a list of ignored apps; Universal Clipboard text/images and file lists from other Apple devices can be ignored separately. Pause recording (remembered across launches) and quick-clear (last 5 min / 15 min / all).
- **Alfred import**: On first launch, Alfred's Clipboard History is imported in the background (read-only; an interrupted import resumes on the next launch).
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
| Type | Filter by text, file paths, image OCR text, source app, or list title (`Image`, `File`, `1592x650`) |
| `↑` / `↓` / `PgUp` / `PgDn` / `Home` / `End` | Navigate entries |
| `↩` or double-click | Paste selected item into the active app |
| `⌥↩` | Type selected single-line text key by key (beeps if a character can't be typed on your layout) |
| `⌘1`–`⌘9` | Paste the 1st–9th row on screen |
| `fn⌫` (`⌦`) | Delete selected item |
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
