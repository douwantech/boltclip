import AppKit
import BoltClipCore
import Carbon.HIToolbox
import Foundation
import Testing

struct PasteboardWriterTests {
    private func item(_ kind: ClipKind, text: String? = nil, paths: [String] = [], image: String? = nil) -> ClipItem {
        ClipItem(
            id: 1, kind: kind, contentHash: "h", textContent: text, ocrText: nil, imageFilename: image,
            imageWidth: 0, imageHeight: 0, filePaths: paths, sourceAppBundleID: nil, sourceAppName: nil,
            createdAt: Date(), lastUsedAt: Date()
        )
    }

    @Test func textIsWrittenExactlyWithTheSelfWriteMarker() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let pb = TestSupport.privatePasteboard()
        defer { pb.releaseGlobally() }

        #expect(PasteboardWriter.write(item(.text, text: "  line one\nline two\n"), to: pb, targetBundleID: nil, imageVault: store.vault))
        #expect(pb.string(forType: .string) == "  line one\nline two\n")
        #expect(PasteboardCapture.carriesSelfWriteMarker(pb))
        #expect(PasteboardCapture.read(pb, settings: .default) == nil)

        pb.clearContents()
        pb.setString("ordinary copy", forType: .string)
        #expect(!PasteboardCapture.carriesSelfWriteMarker(pb))
    }

    @Test func fileListsAreFormattedForTheTargetApp() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let a = store.dir.appendingPathComponent("a.txt")
        let b = store.dir.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let files = item(.files, paths: [a.path, b.path])

        let pb = TestSupport.privatePasteboard()
        defer { pb.releaseGlobally() }

        PasteboardWriter.write(files, to: pb, targetBundleID: nil, imageVault: store.vault)
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.lastPathComponent) == ["a.txt", "b.txt"])
        #expect(pb.string(forType: .string) == "a.txt\nb.txt")
        // Read back through capture (without the marker) it is the same file list.
        var unmarked = PasteboardCapture.read(pb, settings: .default)
        #expect(unmarked == nil, "self-writes are skipped")
        pb.clearContents()
        pb.writeObjects([a as NSURL, b as NSURL])
        unmarked = PasteboardCapture.read(pb, settings: .default)
        #expect(unmarked == .files([a.path, b.path]))

        PasteboardWriter.write(item(.files, paths: ["/tmp/a.txt", "/tmp/b.txt"]), to: pb, targetBundleID: "com.googlecode.iterm2", imageVault: store.vault)
        #expect(pb.string(forType: .string) == "/tmp/a.txt\n/tmp/b.txt")
        #expect((pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).isEmpty)

        PasteboardWriter.write(item(.files, paths: ["/tmp/a.txt"]), to: pb, targetBundleID: "com.microsoft.VSCode", imageVault: store.vault)
        #expect(pb.string(forType: .string) == "a.txt")
        #expect((pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).isEmpty)
    }

    @Test func typeOutIsLimitedToAThousandCharacters() {
        #expect(item(.text, text: String(repeating: "a", count: ClipItem.maxTypeOutLength)).typeableText != nil)
        #expect(item(.text, text: String(repeating: "a", count: ClipItem.maxTypeOutLength + 1)).typeableText == nil)
        #expect(item(.text, text: String(repeating: "å", count: ClipItem.maxTypeOutLength)).typeableText != nil)
    }

    @Test func missingImageLeavesTheClipboardAlone() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let pb = TestSupport.privatePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("user's clipboard", forType: .string)
        #expect(!PasteboardWriter.write(item(.image, image: "gone.png"), to: pb, targetBundleID: nil, imageVault: store.vault))
        #expect(pb.string(forType: .string) == "user's clipboard")
    }

    @Test func imagesPasteFullSizeWithOriginalPNGBytes() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let png = TestSupport.png(width: 2000, height: 1500)
        let stored = try store.vault.store(rawImageData: png)
        let pb = TestSupport.privatePasteboard()
        defer { pb.releaseGlobally() }

        PasteboardWriter.write(item(.image, image: stored.filename), to: pb, targetBundleID: nil, imageVault: store.vault)
        #expect(pb.data(forType: .png) == png)
        let tiff = try #require(pb.data(forType: .tiff))
        #expect(NSBitmapImageRep(data: tiff)?.pixelsWide == 2000)
    }
}

@MainActor
struct KeyboardLayoutTests {
    private func abc() throws -> KeyboardLayoutMap {
        try #require(KeyboardLayoutMap.named("com.apple.keylayout.ABC"))
    }

    @Test func lettersDigitsAndShiftedSymbols() throws {
        let layout = try abc()
        #expect(layout.strokes(for: "aA1!") == [
            KeyStroke(keyCode: CGKeyCode(kVK_ANSI_A)),
            KeyStroke(keyCode: CGKeyCode(kVK_ANSI_A), shift: true),
            KeyStroke(keyCode: CGKeyCode(kVK_ANSI_1)),
            KeyStroke(keyCode: CGKeyCode(kVK_ANSI_1), shift: true),
        ])
        let topRow = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        #expect(layout.strokes(for: "0123456789")?.map(\.keyCode) == topRow.map { CGKeyCode($0) })
        #expect(layout.strokes(for: "å") == [KeyStroke(keyCode: CGKeyCode(kVK_ANSI_A), option: true)])
        #expect(layout.strokes(for: "a\tb")?.map(\.keyCode) == [CGKeyCode(kVK_ANSI_A), CGKeyCode(kVK_Tab), CGKeyCode(kVK_ANSI_B)])
    }

    @Test func everyPrintableASCIICharacterIsTypeable() throws {
        let ascii = String((0x20...0x7E).map { Character(UnicodeScalar($0)!) })
        #expect(try abc().strokes(for: ascii)?.count == 95)
    }

    @Test func untypeableTextIsRejectedWhole() throws {
        let layout = try abc()
        for text in ["密码", "pass é", "🔑", "line\nbreak", "line\rbreak", "line\r\nbreak", ""] {
            #expect(!layout.canType(text), "\(text.debugDescription)")
        }
    }

    @Test func commandVUsesTheLayoutsCommandPosition() throws {
        #expect(try abc().commandKeyCode(for: "v") == CGKeyCode(kVK_ANSI_V))
        if let dvorak = KeyboardLayoutMap.named("com.apple.keylayout.Dvorak") {
            #expect(dvorak.commandKeyCode(for: "v") == CGKeyCode(kVK_ANSI_Period))
        }
        if let dvorakQwerty = KeyboardLayoutMap.named("com.apple.keylayout.DVORAK-QWERTYCMD") {
            #expect(dvorakQwerty.commandKeyCode(for: "v") == CGKeyCode(kVK_ANSI_V))
        }
    }
}
