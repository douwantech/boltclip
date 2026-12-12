import Foundation
import Vision

public enum OCRService {
    /// On-device Vision text recognition (Simplified Chinese, Traditional Chinese, English). Errors give "".
    public static func recognizeTextSync(at imageURL: URL) -> String {
        guard FileManager.default.fileExists(atPath: imageURL.path) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        } catch {
            return ""
        }
    }
}

/// Reads text in images one at a time, newest first, until none is left unread. A newly copied image jumps ahead
/// of any backfill because the queue is re-queried before each image.
public final class OCRIndexer: @unchecked Sendable {
    private let database: HistoryDatabase
    private let imageVault: ImageVault
    private let recognize: @Sendable (URL) -> String
    private let queue = DispatchQueue(label: "com.boltclip.app.ocr", qos: .utility)
    private let lock = NSLock()
    private var running = false
    private var rerun = false

    public init(
        database: HistoryDatabase,
        imageVault: ImageVault,
        recognize: @escaping @Sendable (URL) -> String = OCRService.recognizeTextSync
    ) {
        self.database = database
        self.imageVault = imageVault
        self.recognize = recognize
    }

    /// Starts the loop if it is not already running.
    public func kick() {
        lock.lock()
        if running {
            rerun = true
            lock.unlock()
            return
        }
        running = true
        lock.unlock()
        queue.async { [self] in loop() }
    }

    /// Runs synchronously until every image has been read. For tests.
    public func runUntilIdle() {
        var attempted = Set<Int64>()
        while let item = try? database.nextItemNeedingOCR() {
            // If a result could not be saved the same image comes back; stop instead of spinning.
            guard attempted.insert(item.id).inserted else { return }
            process(item)
        }
    }

    private func loop() {
        while true {
            runUntilIdle()
            lock.lock()
            if rerun {
                rerun = false
                lock.unlock()
                continue
            }
            running = false
            lock.unlock()
            return
        }
    }

    private func process(_ item: ClipItem) {
        let text: String
        if let filename = item.imageFilename {
            text = autoreleasepool { recognize(imageVault.fileURL(for: filename)) }
        } else {
            text = ""
        }
        try? database.updateOCRText(itemID: item.id, text: text)
    }
}
