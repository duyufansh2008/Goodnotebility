import PencilKit
#if canImport(MLKitDigitalInkRecognition)
import MLKitDigitalInkRecognition
import MLKitCommon
#endif

/// No SDK calls until the user explicitly selects Digital Ink. The installed
/// language pack is reusable, whereas all writing stays with the current task.
enum DigitalInkReader {
    #if canImport(MLKitDigitalInkRecognition)
    static func model(_ tag: String) -> DigitalInkRecognitionModel? {
        guard let id = try? DigitalInkRecognitionModelIdentifier.from(languageTag: tag) else { return nil }
        return DigitalInkRecognitionModel(modelIdentifier: id)
    }

    static func installed(_ tag: String) -> Bool {
        guard let model = model(tag) else { return false }
        return ModelManager.modelManager().isModelDownloaded(model)
    }

    static func download(_ tag: String) throws -> Progress {
        try SearchModel.checkPower()
        guard let model = model(tag) else { throw SearchModelError.invalid }
        let conditions = ModelDownloadConditions(allowsCellularAccess: false, allowsBackgroundDownloading: false)
        return ModelManager.modelManager().download(model, conditions: conditions)
    }

    static func remove(_ tag: String) async throws {
        guard let model = model(tag) else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ModelManager.modelManager().deleteDownloadedModel(model) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    static func read(_ drawing: PKDrawing, tag: String) async throws -> [String] {
        try SearchModel.checkPower()
        guard !drawing.strokes.isEmpty, drawing.strokes.count <= 1200, installed(tag),
              let model = model(tag) else { return [] }
        let box = drawing.bounds
        guard box.minX.isFinite, box.minY.isFinite, (0.001...1e8).contains(box.width),
              (0.001...1e8).contains(box.height) else { return [] }
        var segments = [MLKitDigitalInkRecognition.Stroke]()
        var count = 0
        for stroke in drawing.strokes {
            for span in stroke.visibleCenterline {
                guard !stroke.path.isEmpty, span.lowerBound.isFinite, span.upperBound.isFinite,
                      span.lowerBound >= 0, span.upperBound <= CGFloat(stroke.path.count - 1) else { return [] }
                var points = [StrokePoint]()
                var t = span.lowerBound
                while true {
                    let point = stroke.path.count == 1 ? stroke.path[0] : stroke.path.interpolatedPoint(at: t)
                    let p = point.location.applying(stroke.transform)
                    let stamp = (stroke.path.creationDate.timeIntervalSince1970 + point.timeOffset) * 1000
                    guard p.x.isFinite, p.y.isFinite, abs(p.x) < 1e9, abs(p.y) < 1e9,
                          stamp.isFinite, abs(stamp) < 1e15, count < 64000 else { return [] }
                    points.append(StrokePoint(x: Float(p.x - box.minX), y: Float(p.y - box.minY), t: Int(stamp)))
                    count += 1
                    if t >= span.upperBound { break }
                    t = min(span.upperBound, t + 1)
                }
                if !points.isEmpty { segments.append(MLKitDigitalInkRecognition.Stroke(points: points)) }
            }
        }
        guard !segments.isEmpty else { return [] }
        let options = DigitalInkRecognizerOptions(model: model)
        options.maxResultCount = 3
        let reader = DigitalInkRecognizer.digitalInkRecognizer(options: options)
        let area = WritingArea(width: Float(box.width), height: Float(box.height))
        // ML Kit 8.0 accepts nil in the header but constructs std::string from
        // preContext.UTF8String. An isolated line has an empty, non-null prefix.
        let context = DigitalInkRecognitionContext(preContext: "", writingArea: area)
        guard context.preContext != nil else { return [] }
        try SearchModel.checkPower()
        // Keep the SDK recognizer alive until this request returns without sending
        // it to the SDK's completion queue. Only the continuation crosses over.
        defer { withExtendedLifetime(reader) {} }
        let results: [String] = try await withCheckedThrowingContinuation { continuation in
            reader.recognize(ink: MLKitDigitalInkRecognition.Ink(strokes: segments), context: context) { result, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: result?.candidates.prefix(3).map { $0.text } ?? [])
            }
        }
        try SearchModel.checkPower()
        return results
    }
    #else
    static func installed(_ tag: String) -> Bool { false }
    static func download(_ tag: String) throws -> Progress { throw SearchModelError.unavailable }
    static func remove(_ tag: String) async throws {}
    static func read(_ drawing: PKDrawing, tag: String) async throws -> [String] { [] }
    #endif
}

import SwiftUI

@MainActor
final class InkPack: ObservableObject {
    static let shared = InkPack()
    @Published var progress: Progress?
    @Published var issue: String?
    @Published var activeTag: String?
    private init() {
        #if canImport(MLKitDigitalInkRecognition)
        NotificationCenter.default.addObserver(self, selector: #selector(completed(_:)),
                                               name: .mlkitModelDownloadDidSucceed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(completed(_:)),
                                               name: .mlkitModelDownloadDidFail, object: nil)
        #endif
    }
    #if canImport(MLKitDigitalInkRecognition)
    @objc nonisolated private func completed(_ notification: Notification) {
        let success = notification.name == .mlkitModelDownloadDidSucceed
        Task { @MainActor in
            guard let tag = self.activeTag else { return }
            if success && DigitalInkReader.installed(tag) {
                UserDefaults.standard.set(UUID().uuidString, forKey: "inkPackRevision")
            } else {
                self.issue = String(localized: "下载未完成，请检查无线局域网后重试。")
            }
            self.progress = nil
            self.activeTag = nil
        }
    }
    #endif
    func start(_ tag: String) {
        guard activeTag == nil else { return }
        issue = nil
        activeTag = tag
        do { progress = try DigitalInkReader.download(tag) }
        catch { issue = error.localizedDescription; activeTag = nil }
    }
}
