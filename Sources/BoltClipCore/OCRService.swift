import Foundation
import Vision

public final class OCRService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.boltclip.app.ocr", qos: .utility)

    public init() {}

    public func recognizeText(at imageURL: URL, completion: @escaping @Sendable (String) -> Void) {
        queue.async {
            let recognized = Self.recognizeTextSync(at: imageURL)
            completion(recognized)
        }
    }

    public static func recognizeTextSync(at imageURL: URL) -> String {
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
