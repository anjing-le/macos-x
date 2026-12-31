import Foundation
import CoreGraphics
@preconcurrency import Vision
#if !MX_COMPAT
import VisionKit
#endif

enum CaptureTextRecognition {
    typealias Recognizer = (CGImage) async throws -> String

    /// Keep only rendering on the editor/pin queue. Closing, transforming or
    /// editing the original invalidates both queued pixels and in-flight text.
    @MainActor final class Job {
        private let ticket = CaptureImageService.Ticket()
        private var task: Task<Void, Never>?

        func start(on queue: DispatchQueue, render: @escaping (CaptureImageService.Ticket) -> CGImage?,
                   recognize: @escaping Recognizer,
                   completion: @escaping (Job, Result<String, Error>) -> Void) {
            let ticket = ticket
            task = Task { [weak self] in
                guard ticket.valid else { return }
                let image: CGImage? = await withCheckedContinuation { continuation in
                    queue.async {
                        continuation.resume(returning: autoreleasepool { ticket.valid ? render(ticket) : nil })
                    }
                }
                guard ticket.valid else { return }
                let result: Result<String, Error>
                do {
                    guard let image else { throw CaptureFailure.cancelled }
                    result = .success(try await recognize(image))
                } catch { result = .failure(error) }
                guard let self, ticket.valid else { return }
                self.task = nil
                completion(self, result)
            }
        }

        func cancel() {
            ticket.cancel()
            task?.cancel()
            task = nil
        }
    }

    private static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US"]

    /// Use Live Text only for an explicit copy action. No launch-time model
    /// warmup, persistent analyzer, screen access or result cache.
    static func recognize(_ image: CGImage) async throws -> String {
        let timing = CaptureTiming()
        #if !MX_COMPAT
        if #available(macOS 13, *), ImageAnalyzer.isSupported {
            return try await extract(primary: {
                var config = ImageAnalyzer.Configuration(.text)
                let supported = ImageAnalyzer.supportedTextRecognitionLanguages
                config.locales = preferredLanguages.filter(supported.contains)
                let analysis = try await ImageAnalyzer().analyze(image, orientation: .up, configuration: config)
                try Task.checkCancellation()
                timing.record("ocr.live-text")
                return analysis.transcript.split(whereSeparator: \.isNewline).prefix(2000).joined(separator: "\n")
            }, fallback: {
                timing.record("ocr.live-text.failed")
                return try await vision(image)
            })
        }
        #endif
        return try await vision(image)
    }

    /// A valid empty result ends the request. Neither a blank image nor a
    /// cancelled request should start another model.
    static func extract(primary: () async throws -> String, fallback: () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        do {
            return try await primary()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return try await fallback()
        }
    }

    private static let visionQueue = DispatchQueue(label: "cc.anjing.macos-x.capture.vision", qos: .userInitiated)
    private static func vision(_ image: CGImage) async throws -> String {
        let timing = CaptureTiming()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if #available(macOS 13, *) { request.automaticallyDetectsLanguage = true }
        request.usesLanguageCorrection = true
        let languages: [String]?
        if #available(macOS 12, *) { languages = try? request.supportedRecognitionLanguages() }
        else { languages = try? VNRecognizeTextRequest.supportedRecognitionLanguages(for: .accurate, revision: request.revision) }
        if let supported = languages { request.recognitionLanguages = preferredLanguages.filter(supported.contains) }
        let ticket = CaptureImageService.Ticket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                visionQueue.async {
                    let result: Result<String, Error> = autoreleasepool {
                        Result {
                            guard ticket.valid else { throw CancellationError() }
                            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                            guard ticket.valid else { throw CancellationError() }
                            timing.record("ocr.vision")
                            return (request.results ?? []).prefix(2000).compactMap { $0.topCandidates(1).first?.string }
                                .joined(separator: "\n")
                        }
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            ticket.cancel()
            request.cancel()
        }
    }
}
