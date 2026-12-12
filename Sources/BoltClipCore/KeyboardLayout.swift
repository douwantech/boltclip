import Carbon.HIToolbox
import CoreGraphics
import Foundation

public struct KeyStroke: Equatable, Hashable, Sendable {
    public var keyCode: CGKeyCode
    public var shift: Bool
    public var option: Bool
    public var command: Bool

    public init(keyCode: CGKeyCode, shift: Bool = false, option: Bool = false, command: Bool = false) {
        self.keyCode = keyCode
        self.shift = shift
        self.option = option
        self.command = command
    }
}

/// Maps characters to the single key press that types them under a keyboard layout, so text can be typed out as
/// real key codes. Screen Sharing and other remote-desktop clients forward key codes, not Unicode strings.
public struct KeyboardLayoutMap: Sendable {
    private let table: [Character: KeyStroke]
    private let layoutData: Data
    private let keyboardType: UInt32

    /// Modifier sets tried in order; the first mapping found for a character wins.
    private static let modifierSets: [(shift: Bool, option: Bool)] = [
        (false, false), (true, false), (false, true), (true, true),
    ]

    public init?(layoutData: Data, keyboardType: UInt32) {
        guard !layoutData.isEmpty else { return nil }
        self.layoutData = layoutData
        self.keyboardType = keyboardType
        var table: [Character: KeyStroke] = [:]
        for set in Self.modifierSets {
            for code in 0..<128 {
                guard let ch = Self.translate(
                    layoutData, keyCode: UInt16(code), shift: set.shift, option: set.option, command: false,
                    keyboardType: keyboardType
                ) else { continue }
                if table[ch] == nil {
                    table[ch] = KeyStroke(keyCode: CGKeyCode(code), shift: set.shift, option: set.option)
                }
            }
        }
        self.table = table
    }

    /// The layout the user is typing with right now. Call on the main thread.
    public static func current() -> KeyboardLayoutMap? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return make(from: source)
    }

    /// A specific installed layout, such as `com.apple.keylayout.ABC`. Call on the main thread.
    public static func named(_ inputSourceID: String) -> KeyboardLayoutMap? {
        let filter = [kTISPropertyInputSourceID as String: inputSourceID] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first
        else {
            return nil
        }
        return make(from: source)
    }

    private static func make(from source: TISInputSource) -> KeyboardLayoutMap? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return KeyboardLayoutMap(layoutData: data, keyboardType: UInt32(LMGetKbdType()))
    }

    /// One stroke per character, or nil if any character can't be typed with a single key press (line breaks,
    /// dead-key characters, CJK, emoji, …). Nothing is ever typed partially.
    public func strokes(for text: String) -> [KeyStroke]? {
        var out: [KeyStroke] = []
        out.reserveCapacity(text.count)
        for ch in text {
            if ch.isNewline { return nil }
            guard let stroke = table[ch] else { return nil }
            out.append(stroke)
        }
        return out
    }

    public func canType(_ text: String) -> Bool {
        !text.isEmpty && strokes(for: text) != nil
    }

    /// The key that produces `character` while ⌘ is held. Layouts such as "Dvorak – QWERTY ⌘" switch to QWERTY
    /// under ⌘, so the plain mapping would send the wrong shortcut.
    public func commandKeyCode(for character: Character) -> CGKeyCode? {
        for code in 0..<128 {
            if Self.translate(
                layoutData, keyCode: UInt16(code), shift: false, option: false, command: true, keyboardType: keyboardType
            ) == character {
                return CGKeyCode(code)
            }
        }
        return nil
    }

    private static func translate(
        _ layoutData: Data, keyCode: UInt16, shift: Bool, option: Bool, command: Bool, keyboardType: UInt32
    ) -> Character? {
        var modifiers: UInt32 = 0
        if shift { modifiers |= UInt32(shiftKey >> 8) }
        if option { modifiers |= UInt32(optionKey >> 8) }
        if command { modifiers |= UInt32(cmdKey >> 8) }

        var deadKeyState: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDown), modifiers, keyboardType, 0,
                &deadKeyState, buffer.count, &length, &buffer
            )
        }
        guard status == noErr, deadKeyState == 0, length > 0 else { return nil }
        let string = String(utf16CodeUnits: buffer, count: length)
        guard string.count == 1, let ch = string.first else { return nil }
        // Control characters (Return, Esc, arrows, …) are never part of typed text, except Tab.
        if ch != "\t", ch.unicodeScalars.allSatisfy({ CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        return ch
    }
}
