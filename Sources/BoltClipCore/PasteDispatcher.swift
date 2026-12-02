import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

public enum PasteDispatcher {
    // Nonisolated wrapper avoids Swift 6 concurrency warnings on the C global kAXTrustedCheckOptionPrompt.
    public static func hasAccessibilityPermission(prompt: Bool) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    public static func writeToPasteboard(item: ClipItem, imageVault: ImageVault) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()

        // Tag the pasteboard briefly so our own watcher ignores the write we just triggered.
        switch item.kind {
        case .text:
            guard let text = item.textContent else { return false }
            pb.setString(text, forType: .string)
            pb.setData(Data(), forType: PasteboardFilter.internalMarkerType)
            return true
        case .image:
            guard let filename = item.imageFilename,
                  let data = imageVault.loadData(filename: filename)
            else { return false }
            pb.setData(data, forType: .png)
            if let image = NSImage(data: data), let tiff = image.tiffRepresentation {
                pb.setData(tiff, forType: .tiff)
            }
            pb.setData(Data(), forType: PasteboardFilter.internalMarkerType)
            return true
        case .files:
            let urls = item.filePaths.map { NSURL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return false }
            let ok = pb.writeObjects(urls)
            if ok {
                pb.setData(Data(), forType: PasteboardFilter.internalMarkerType)
            }
            return ok
        }
    }

    public static func sendCommandV(afterDelay delay: TimeInterval = 0.06) {
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) {
            guard hasAccessibilityPermission(prompt: false) else { return }
            guard let source = CGEventSource(stateID: .hidSystemState) else { return }
            let vKey = CGKeyCode(kVK_ANSI_V)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
            else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    /// Simulates typing single-line text character by character without touching the system pasteboard.
    /// Useful for fields that block paste (such as remote desktop lock screens or password prompts).
    public static func typeKeystrokes(_ text: String, afterDelay delay: TimeInterval = 0.12) {
        let singleLine = sanitizeForTyping(text)
        guard !singleLine.isEmpty else { return }

        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) {
            guard hasAccessibilityPermission(prompt: false) else { return }
            guard let source = CGEventSource(stateID: .hidSystemState) else { return }
            for scalar in singleLine.unicodeScalars {
                var units = Array(String(scalar).utf16)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                else { continue }
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                usleep(6_000)
            }
        }
    }

    /// Strips line breaks and control characters so keystroke typing stays safe on single-line inputs.
    public static func sanitizeForTyping(_ text: String) -> String {
        let firstLine = text.components(separatedBy: .newlines).first ?? ""
        return String(firstLine.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        })
    }
}
