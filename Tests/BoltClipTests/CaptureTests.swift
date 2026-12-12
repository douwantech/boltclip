import AppKit
import BoltClipCore
import Foundation
import Testing

struct CaptureTests {
    private let remote = NSPasteboard.PasteboardType(PasteboardCapture.remoteClipboardType)

    private func capture(_ settings: ClipSettings = .default, _ fill: (NSPasteboard) -> Void) -> CapturedContent? {
        let pb = TestSupport.privatePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        fill(pb)
        return PasteboardCapture.read(pb, settings: settings, homeDirectory: "/Users/me")
    }

    private func item(_ build: (NSPasteboardItem) -> Void) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        build(item)
        return item
    }

    @Test func textIsStoredExactlyAndWhitespaceOnlyIsNotAClip() {
        #expect(capture { $0.setString("  hello\n", forType: .string) } == .text("  hello\n"))
        #expect(capture { $0.setString(" \n\t", forType: .string) } == nil)
    }

    @Test func concealedTransientAndPasswordManagerMarkers() {
        let concealed = NSPasteboard.PasteboardType(PasteboardCapture.concealedType)
        #expect(capture { pb in
            pb.writeObjects([item { $0.setString("hunter2", forType: .string); $0.setData(Data(), forType: concealed) }])
        } == nil)

        var allowConcealed = ClipSettings.default
        allowConcealed.ignoreConcealedContent = false
        #expect(capture(allowConcealed) { pb in
            pb.writeObjects([item { $0.setString("hunter2", forType: .string); $0.setData(Data(), forType: concealed) }])
        } == .text("hunter2"))

        for marker in ["org.nspasteboard.TransientType", "com.agilebits.onepassword"] {
            #expect(capture(allowConcealed) { pb in
                pb.writeObjects([item {
                    $0.setString("secret", forType: .string)
                    $0.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
                }])
            } == nil)
        }
    }

    @Test func markerOnASecondItemStillCounts() {
        #expect(capture { pb in
            pb.writeObjects([
                item { $0.setString("first", forType: .string) },
                item { $0.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) },
            ])
        } == nil)
    }

    @Test func selfWritesAreNeverCaptured() {
        #expect(capture { pb in
            pb.writeObjects([item { $0.setString("mine", forType: .string); $0.setData(Data(), forType: PasteboardCapture.selfWriteType) }])
        } == nil)
    }

    @Test func universalClipboardRulesPerKind() {
        let remoteText: (NSPasteboard) -> Void = { pb in
            pb.writeObjects([self.item { $0.setString("from phone", forType: .string); $0.setData(Data(), forType: self.remote) }])
        }
        let remoteFile: (NSPasteboard) -> Void = { pb in
            pb.writeObjects([self.item {
                $0.setString(URL(fileURLWithPath: "/tmp/a.pdf").absoluteString, forType: .fileURL)
                $0.setData(Data(), forType: self.remote)
            }])
        }
        #expect(capture(.default, remoteText) == .text("from phone"))
        #expect(capture(.default, remoteFile) == nil)

        var ignoreText = ClipSettings.default
        ignoreText.ignoreRemoteTextAndImages = true
        ignoreText.ignoreRemoteFiles = false
        #expect(capture(ignoreText, remoteText) == nil)
        #expect(capture(ignoreText, remoteFile) == .files(["/tmp/a.pdf"]))
    }

    @Test func fileURLsBeatTheFileNameText() {
        #expect(capture { pb in
            pb.writeObjects([item {
                $0.setString(URL(fileURLWithPath: "/Users/me/Documents/report.pdf").absoluteString, forType: .fileURL)
                $0.setString("report.pdf", forType: .string)
            }])
        } == .files(["/Users/me/Documents/report.pdf"]))
    }

    @Test func richTextBeatsThePictureButPlainTextLosesToAnImage() {
        let png = TestSupport.png(width: 4, height: 4)
        #expect(capture { pb in
            pb.writeObjects([item {
                $0.setString("A1 B1", forType: .string)
                $0.setString("<b>A1</b>", forType: .html)
                $0.setData(png, forType: .png)
            }])
        } == .text("A1 B1"))

        #expect(capture { pb in
            pb.writeObjects([item {
                $0.setString("https://example.com/cat.png", forType: .string)
                $0.setData(png, forType: .png)
            }])
        } == .image(png))
    }

    @Test func imageFlavoursAndPerKindToggles() {
        let png = TestSupport.png(width: 4, height: 4)
        #expect(capture { $0.setData(png, forType: .png) } == .image(png))

        var off = ClipSettings.default
        off.recordText = false
        off.recordImages = false
        #expect(capture(off) { $0.setString("text", forType: .string) } == nil)
        #expect(capture(off) { $0.setData(png, forType: .png) } == nil)
    }

    @Test func maxLengthCountsUTF16AndSkipsWholeText() {
        var settings = ClipSettings.default
        settings.maxTextLength = 5
        #expect(capture(settings) { $0.setString("12345", forType: .string) } == .text("12345"))
        #expect(capture(settings) { $0.setString("123456", forType: .string) } == nil)
        // One emoji is two UTF-16 units.
        settings.maxTextLength = 3
        #expect(capture(settings) { $0.setString("😀a", forType: .string) } == .text("😀a"))
        #expect(capture(settings) { $0.setString("😀😀", forType: .string) } == nil)
    }

    @Test func appPrivateImagePaths() {
        let home = "/Users/me"
        let privatePaths = [
            "/Users/me/Pictures/Photos Library.photoslibrary/resources/renders/3/x.jpeg",
            "/Volumes/Disk/Family.PhotosLibrary/originals/A/IMG_0001.heic",
            "/Users/me/Library/Containers/com.tencent.xinWeChat/Data/temp/RWTemp/2026-11/c14c.png",
            "/Users/me/Library/Application Support/CleanShot/media/shot.png",
            "/Users/me/Library/Caches/com.example/img.jpg",
            "/Users/me/Library/Group Containers/group.com.example/img.webp",
            "/private/var/folders/xy/T/img.png",
            "/tmp/img.png",
        ]
        for path in privatePaths {
            #expect(PasteboardCapture.isAppPrivateImagePath(path, homeDirectory: home), "\(path)")
        }
        let userPaths = [
            "/Users/me/Pictures/截图/shot.png",
            "/Users/me/Downloads/photo.jpeg",
            "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/photo.jpeg",
            "/Users/me/Library/CloudStorage/Dropbox/photo.jpeg",
            "/Users/me/Pictures/Photos Library.photoslibrary",
            "/Users/me/Pictures/Photos Library.photoslibrary/originals/clip.mov",
            "/Users/me/Library/Containers/com.tencent.xinWeChat/Data/temp/a.gif",
        ]
        for path in userPaths {
            #expect(!PasteboardCapture.isAppPrivateImagePath(path, homeDirectory: home), "\(path)")
        }
    }

    @Test func appPrivateImageCopyBecomesAnImage() throws {
        let dir = try TestSupport.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // The temp dir lives under /var/folders, an app-private location.
        let file = dir.appendingPathComponent("c14c.png")
        let png = TestSupport.png(width: 6, height: 6)
        try png.write(to: file)

        let declared = capture { pb in
            pb.writeObjects([self.item {
                $0.setString(file.absoluteString, forType: .fileURL)
                $0.setData(TestSupport.tiff(width: 6, height: 6), forType: .tiff)
            }])
        }
        #expect(declared == .image(png), "the file's own bytes are preferred over the pasteboard TIFF")

        let undeclared = capture { pb in
            pb.writeObjects([self.item { $0.setString(file.absoluteString, forType: .fileURL) }])
        }
        #expect(undeclared == .files([file.path]))

        let two = capture { pb in
            pb.writeObjects([
                self.item {
                    $0.setString(file.absoluteString, forType: .fileURL)
                    $0.setData(png, forType: .png)
                },
                self.item { $0.setString(dir.appendingPathComponent("b.png").absoluteString, forType: .fileURL) },
            ])
        }
        #expect(two?.kind == .files)
    }

    @Test func completeImageCheck() {
        let png = TestSupport.png(width: 8, height: 8)
        let jpeg = TestSupport.encode([TestSupport.makeImage(width: 8, height: 8)], as: .jpeg)
        let tiff = TestSupport.tiff(width: 8, height: 8)
        #expect(PasteboardCapture.isCompleteImage(png))
        #expect(PasteboardCapture.isCompleteImage(jpeg))
        #expect(PasteboardCapture.isCompleteImage(tiff))
        #expect(!PasteboardCapture.isCompleteImage(png.prefix(png.count / 2)))
        #expect(!PasteboardCapture.isCompleteImage(jpeg.prefix(jpeg.count / 2)))
        #expect(!PasteboardCapture.isCompleteImage(Data()))
        #expect(!PasteboardCapture.isCompleteImage(Data("not an image".utf8)))
    }

    @Test func sourceAttributionAfterAppSwitch() {
        let iterm = AppIdentity(bundleID: "com.googlecode.iterm2", name: "iTerm2", path: "/Applications/iTerm.app")
        let chrome = AppIdentity(bundleID: "com.google.Chrome", name: "Google Chrome", path: "/Applications/Google Chrome.app")
        let t0 = Date(timeIntervalSince1970: 1_000)
        var tracker = SourceAppTracker()
        tracker.didActivate(iterm, at: t0)
        tracker.didActivate(chrome, at: t0.addingTimeInterval(10))

        #expect(tracker.source(at: t0.addingTimeInterval(10.4), frontmost: chrome) == iterm)
        #expect(tracker.source(at: t0.addingTimeInterval(11.5), frontmost: chrome) == chrome)

        // Re-activating the same app is not a switch.
        tracker.didActivate(chrome, at: t0.addingTimeInterval(20))
        #expect(tracker.source(at: t0.addingTimeInterval(20.2), frontmost: chrome) == chrome)
    }
}
