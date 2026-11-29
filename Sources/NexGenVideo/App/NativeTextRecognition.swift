import CoreGraphics
import Vision

enum NativeTextRecognition {
    struct Recognition {
        let observations: [VNRecognizedTextObservation]
        let level: String
        let accurateFailure: String?

        var evidence: [String: Any] {
            var value: [String: Any] = ["recognitionLevel": level]
            if let accurateFailure { value["accurateRecognitionFailure"] = accurateFailure }
            return value
        }
    }

    // macOS VMs lack the Neural Engine models accurate recognition needs; fast recognition reads the same pixels.
    static func recognize(_ image: CGImage, correctingLanguage: Bool) throws -> Recognition {
        do {
            return Recognition(observations: try perform(image, level: .accurate, correctingLanguage: correctingLanguage),
                               level: "accurate", accurateFailure: nil)
        } catch {
            let failure = String(describing: error)
            return Recognition(observations: try perform(image, level: .fast, correctingLanguage: correctingLanguage),
                               level: "fast", accurateFailure: failure)
        }
    }

    private static func perform(_ image: CGImage, level: VNRequestTextRecognitionLevel,
                                correctingLanguage: Bool) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = correctingLanguage
        request.minimumTextHeight = 0
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results ?? []
    }
}
