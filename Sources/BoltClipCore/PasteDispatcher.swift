import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Puts history entries back on a pasteboard, formatted for the app that will receive them.
public enum PasteboardWriter {
    public static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    /// Terminals get file lists as full paths, one per line.
    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "org.alacritty",
        "net.kovidgoyal.kitty", "co.zeit.hyper", "com.github.wez.wezterm", "com.raphael.rio", "org.tabby",
        "dev.commandline.wave", "com.mitchellh.ghostty",
    ]

    /// Text-only editors and IDEs get file lists as file names, one per line.
    public static let textEditorBundleIDs: Set<String> = [
        "com.apple.dt.Xcode", "com.google.android.studio", "com.sublimetext.4", "com.sublimetext.3",
        "com.microsoft.VSCode", "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm",
        "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce", "com.jetbrains.goland", "com.jetbrains.CLion",
        "com.jetbrains.PhpStorm", "com.jetbrains.rubymine", "com.jetbrains.rider", "com.jetbrains.fleet",
        "dev.zed.Zed", "com.panic.Nova", "com.barebones.bbedit", "abnerworks.Typora", "com.cursor.Cursor",
        "com.macromates.TextMate", "com.coteditor.CotEditor", "com.neovide.neovide", "com.qvacua.VimR",
        "com.codeium.windsurf", "com.trae.Trae",
    ]

    /// Replaces the pasteboard's contents with the entry. Everything written carries the self-write marker.
    @discardableResult
    public static func write(
        _ item: ClipItem,
        to pasteboard: NSPasteboard,
        targetBundleID: String?,
        imageVault: ImageVault
    ) -> Bool {
        var items: [NSPasteboardItem] = []
        switch item.kind {
        case .text:
            guard let text = item.textContent else { return false }
            let entry = NSPasteboardItem()
            entry.setString(text, forType: .string)
            items = [entry]

        case .image:
            // A missing original leaves the user's clipboard alone instead of replacing it with nothing.
            guard let filename = item.imageFilename,
                  let data = imageVault.loadData(filename: filename),
                  let tiff = NSImage(data: data)?.tiffRepresentation
            else {
                return false
            }
            let entry = NSPasteboardItem()
            if LosslessPNG.isPNG(data) {
                // Many apps prefer PNG, and the exact bytes keep transparency.
                entry.setData(data, forType: .png)
            }
            entry.setData(tiff, forType: .tiff)
            items = [entry]

        case .files:
            let paths = item.filePaths
            guard !paths.isEmpty else { return false }
            let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
            if let target = targetBundleID, terminalBundleIDs.contains(target) {
                let entry = NSPasteboardItem()
                entry.setString(paths.joined(separator: "\n"), forType: .string)
                items = [entry]
            } else if let target = targetBundleID, textEditorBundleIDs.contains(target) {
                let entry = NSPasteboardItem()
                entry.setString(names.joined(separator: "\n"), forType: .string)
                items = [entry]
            } else {
                items = paths.map { path in
                    let entry = NSPasteboardItem()
                    entry.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                    return entry
                }
                items[0].setPropertyList(paths, forType: filenamesType)
                items[0].setString(names.joined(separator: "\n"), forType: .string)
            }
        }

        items[0].setData(Data(), forType: PasteboardCapture.selfWriteType)
        pasteboard.clearContents()
        return pasteboard.writeObjects(items)
    }
}

/// Synthesizes keystrokes for auto-paste (⌘V) and type-out (⌥↩).
public enum KeySender {
    // Left-hand device-dependent modifier bits. Remote-desktop clients read these instead of the abstract flags.
    private static let leftShiftBit: UInt64 = 0x02
    private static let leftCommandBit: UInt64 = 0x08
    private static let leftOptionBit: UInt64 = 0x20

    private static let queue = DispatchQueue(label: "com.boltclip.app.keys", qos: .userInteractive)

    public static func hasAccessibilityPermission(prompt: Bool) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// ⌘V on whichever key types "v" while ⌘ is held in the current layout (ANSI V if that can't be determined).
    @MainActor
    public static func sendPaste(to pid: pid_t?) {
        let vKey = KeyboardLayoutMap.current()?.commandKeyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        send([KeyStroke(keyCode: vKey, command: true)], to: pid)
    }

    /// Posts each stroke to the target process (or the HID tap if there is none): 30 ms before the first,
    /// then 20 ms after every stroke, so a remote screen receives the keys one at a time.
    public static func send(_ strokes: [KeyStroke], to pid: pid_t?) {
        queue.async {
            usleep(30_000)
            guard let source = CGEventSource(stateID: .privateState) else { return }
            for stroke in strokes {
                post(stroke, source: source, pid: pid)
                usleep(20_000)
            }
        }
    }

    private static func post(_ stroke: KeyStroke, source: CGEventSource, pid: pid_t?) {
        var modifiers: [(key: Int, flags: UInt64)] = []
        if stroke.command { modifiers.append((kVK_Command, CGEventFlags.maskCommand.rawValue | leftCommandBit)) }
        if stroke.shift { modifiers.append((kVK_Shift, CGEventFlags.maskShift.rawValue | leftShiftBit)) }
        if stroke.option { modifiers.append((kVK_Option, CGEventFlags.maskAlternate.rawValue | leftOptionBit)) }
        let allFlags = CGEventFlags(rawValue: modifiers.reduce(0) { $0 | $1.flags })

        func emit(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = flags
            if let pid {
                event.postToPid(pid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }

        for modifier in modifiers {
            emit(CGKeyCode(modifier.key), down: true, flags: allFlags)
        }
        emit(stroke.keyCode, down: true, flags: allFlags)
        emit(stroke.keyCode, down: false, flags: allFlags)
        for modifier in modifiers.reversed() {
            emit(CGKeyCode(modifier.key), down: false, flags: [])
        }
    }
}
