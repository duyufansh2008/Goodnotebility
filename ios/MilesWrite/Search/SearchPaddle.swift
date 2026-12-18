import NoteOCR
import Accelerate
import UIKit

/// Confined to the BoardSearchIndex actor. Like search-ocr.ts, keep separate sessions
/// for detection and recognition.
final class PaddleSearch {
    let model: SearchModel
    private var detector: NoteOCRSession?
    private let detectorAsset: SearchAsset
    private var verifyDetectorOnOpen = false
    private var recognizer: NoteOCRSession?
    private var longLines: NoteOCRSession?
    private var failedLongLines = false
    let includesImages = InkOptions.images
    private var shortLines: NoteOCRSession?
    private let recognizerAsset: SearchAsset
    let requestedCoreML: Bool
    static let paddedWidth = 320
    static func canUseCoreML(width: Int) -> Bool { (1...paddedWidth).contains(width) }
    static func prefersCoreML(_ model: SearchModel) -> Bool {
        (model == .small || model == .medium) && (UserDefaults.standard.object(forKey: "ocrCoreML") as? Bool ?? true)
    }
    var matchesPreference: Bool { requestedCoreML == Self.prefersCoreML(model) }
    private var reviewer: NoteOCRSession?
    private let reviewAsset: SearchAsset?
    private var parked = false
    private var declinedCoreML = false
    private(set) var needsRepair = false
    private let dictionary: [String]

    final class Reading {
        let text: String, alternatives: [String]
        let confidence: Float
        init(_ text: String, alternatives: [String], confidence: Float) {
            self.text = text
            self.alternatives = alternatives
            self.confidence = confidence
        }

        // CTC timesteps can drift between models. Compare complete lines, keeping the
        // other hypothesis searchable instead of mixing characters at unrelated positions.
        func reviewed(by second: Reading) -> Reading {
            let useSecond = text.isEmpty || (text.count == second.text.count &&
                confidence < 0.8 && second.confidence >= confidence + 0.15)
            let best = useSecond ? second : self
            let other = useSecond ? self : second
            var variants = best.alternatives
            for candidate in [other.text] + other.alternatives where
                !candidate.isEmpty && candidate != best.text && !variants.contains(candidate) {
                variants.append(candidate)
            }
            return Reading(best.text, alternatives: variants, confidence: best.confidence)
        }
    }

    init(_ model: SearchModel) throws {
        let files = SearchAsset.suite(model)
        let needed = model == .quality ? 4 : 3
        guard files.count == needed else { throw SearchModelError.invalid }
        self.model = model
        dictionary = try JSONDecoder().decode([String].self, from: Data(contentsOf: files[0].url))
        detectorAsset = files[1]
        recognizerAsset = files[2]
        requestedCoreML = Self.prefersCoreML(model)
        reviewAsset = model == .quality ? files[3] : nil
        try loadRecognizers()
    }

    /// Keep only the small dictionary, verified asset identities and provider preference.
    /// Called by the owning actor with no active recognition operation.
    func park() {
        detector = nil
        shortLines = nil
        longLines = nil
        recognizer = nil
        reviewer = nil
        parked = true
        verifyDetectorOnOpen = true
    }

    /// No download here. A purged/changed asset must go through explicit preparation again.
    func restoreIfNeeded() throws {
        guard parked else { return }
        try SearchModel.checkPower()
        try verifyLocal(recognizerAsset)
        if let reviewAsset { try verifyLocal(reviewAsset) }
        try loadRecognizers()
        parked = false
    }

    private func verifyLocal(_ asset: SearchAsset) throws {
        do {
            guard try asset.verified(asset.url) else { throw SearchModelError.invalid }
        } catch is CancellationError { throw CancellationError() }
        catch { needsRepair = true; throw error }
    }

    private func loadRecognizers() throws {
        let timing = BoardSignposts.begin("OCR session")
        defer { BoardSignposts.end("OCR session", timing) }
        var accelerated: NoteOCRSession?
        if requestedCoreML && !declinedCoreML {
            accelerated = try? NoteOCRSession(path: recognizerAsset.url.path, preferCoreML: true)
        }
        let cpu: NoteOCRSession? = accelerated == nil ? try NoteOCRSession(path: recognizerAsset.url.path) : nil
        try SearchModel.checkPower()
        let second = try reviewAsset.map { try NoteOCRSession(path: $0.url.path) }
        // Publish only after every mandatory graph opened successfully.
        shortLines = accelerated
        recognizer = cpu
        reviewer = second
        declinedCoreML = requestedCoreML && accelerated == nil
        UserDefaults.standard.set(accelerated != nil, forKey: "ocrCoreMLRegistered")
    }

    private func run(_ image: CGImage, region: CGRect, width: Int, height: Int, detect: Bool,
                     session: NoteOCRSession, padded: Int = 320) throws -> Data {
        try SearchModel.checkPower()
        let tensorWidth = detect ? width : max(padded, width)
        guard width > 0, height > 0, region.width > 0, region.height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self),
              let data = NSMutableData(length: 3 * tensorWidth * height * MemoryLayout<Float>.stride) else {
            throw SearchModelError.invalid
        }
        let sx = CGFloat(width) / region.width, sy = CGFloat(height) / region.height
        let x = -region.minX * sx
        let y = (region.maxY - CGFloat(image.height)) * sy
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: x, y: y, width: CGFloat(image.width) * sx, height: CGFloat(image.height) * sy))
        let floats = data.mutableBytes.assumingMemoryBound(to: Float.self)
        for channel in 0..<3 {
            let mean: Float = detect ? [0.485, 0.456, 0.406][channel] : 0.5
            let scale: Float = detect ? [0.229, 0.224, 0.225][channel] : 0.5
            for row in 0..<height {
                let src = row * width * 4 + 2 - channel
                let dst = (channel * height + row) * tensorWidth
                // Leave the padded part of the recognition tensor zeroed. Keep the scalar
                // operation order so that the CPU path uses the same normalization.
                let target = floats.advanced(by: dst)
                let length = vDSP_Length(width)
                var divisor: Float = 255, offset = -mean, spread = scale
                vDSP_vfltu8(bytes.advanced(by: src), 4, target, 1, length)
                vDSP_vsdiv(target, 1, &divisor, target, 1, length)
                vDSP_vsadd(target, 1, &offset, target, 1, length)
                vDSP_vsdiv(target, 1, &spread, target, 1, length)
            }
        }
        return try session.run(data, width: tensorWidth, height: height, classes: detect ? 0 : dictionary.count)
    }

    static func decode(_ values: [Float], dictionary: [String]) throws -> (String, [String]) {
        let result = try values.withUnsafeBufferPointer {
            try decodeScores(UnsafeRawBufferPointer($0), dictionary: dictionary)
        }
        return (result.text, result.alternatives)
    }

    // NoteOCR returns process-native C Float bytes. Borrow them for this synchronous decode;
    // no alignment assumption, rebinding, byte-order conversion or pointer outside this call.
    static func decodeScores(_ bytes: UnsafeRawBufferPointer, dictionary: [String]) throws -> Reading {
        let floatSize = MemoryLayout<Float>.stride
        let classes = dictionary.count
        let count = bytes.count / floatSize
        guard bytes.count % floatSize == 0, classes > 1, count % classes == 0
        else { throw SearchModelError.invalid }
        func score(_ index: Int) -> Float {
            bytes.loadUnaligned(fromByteOffset: index * floatSize, as: Float.self)
        }

        var tokens = [String](), choices = [(Int, String)](), previous = -1
        var sum: Float = 0
        for offset in stride(from: 0, to: count, by: classes) {
            var best = 0, second = 0
            var bestScore = score(offset)
            var secondScore = bestScore
            for index in 1..<classes {
                let value = score(offset + index)
                if value > bestScore {
                    second = best
                    secondScore = bestScore
                    best = index
                    bestScore = value
                } else if second == best || value > secondScore {
                    second = index
                    secondScore = value
                }
            }
            if best > 0 && best != previous {
                if second > 0 && secondScore > 0.12 && choices.count < 4 {
                    choices.append((tokens.count, dictionary[second]))
                }
                tokens.append(dictionary[best])
                sum += bestScore
            }
            previous = best
        }
        let variants = choices.map { index, replacement in
            var alternate = tokens
            alternate[index] = replacement
            return alternate.joined()
        }
        return Reading(tokens.joined().trimmingCharacters(in: .whitespacesAndNewlines),
                       alternatives: variants, confidence: sum / Float(max(1, tokens.count)))
    }

    // Only open a second session when we encounter a line wider than the
    // recognizer's usual padding. Never resize or truncate a line to fit the EP.
    private func cpuRecognizer() throws -> NoteOCRSession {
        if let recognizer { return recognizer }
        guard try recognizerAsset.verified(recognizerAsset.url) else { throw SearchModelError.invalid }
        let cpu = try NoteOCRSession(path: recognizerAsset.url.path)
        recognizer = cpu
        return cpu
    }

    func readLine(_ image: CGImage) throws -> Reading {
        try restoreIfNeeded()
        return try read(image, region: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    private func read(_ image: CGImage, region: CGRect) throws -> Reading {
        let width = Int(min(1280, max(1, ceil(48 * region.width / region.height))))
        func recognize(_ session: NoteOCRSession, padded: Int = 320) throws -> Reading {
            try autoreleasepool {
                let scores = try run(image, region: region, width: width, height: 48, detect: false, session: session, padded: padded)
                return try scores.withUnsafeBytes { try Self.decodeScores($0, dictionary: dictionary) }
            }
        }
        if Self.canUseCoreML(width: width), let shortLines {
            let interval = BoardSignposts.begin("OCR Core ML line")
            defer { BoardSignposts.end("OCR Core ML line", interval) }
            do {
                return try recognize(shortLines)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A failed provider is retired for this model's lifetime. Retry
                // this same region on the normal CPU session below.
                declinedCoreML = true
                self.shortLines = nil
                UserDefaults.standard.set(false, forKey: "ocrCoreMLRegistered")
            }
        }
        if width > 320 && width <= 640 && shortLines != nil && !failedLongLines {
            try SearchModel.checkPower()
            do {
                if longLines == nil { longLines = try NoteOCRSession(path: recognizerAsset.url.path, coreMLWidth: 640) }
                if let longLines { return try recognize(longLines, padded: 640) }
            } catch is CancellationError { throw CancellationError() }
            catch { failedLongLines = true; longLines = nil }
        }
        let interval = BoardSignposts.begin("OCR CPU line")
        defer { BoardSignposts.end("OCR CPU line", interval) }
        let primary = try recognize(cpuRecognizer())
        guard let reviewer else { return primary }
        return try primary.reviewed(by: recognize(reviewer))
    }

    /// Four-connected components, with right/left edges kept separate to avoid row wrap.
    static func regions(_ probabilities: [Float], width: Int, height: Int, medium: Bool = false) -> [CGRect] {
        guard width > 0, height > 0, probabilities.count == width * height else { return [] }
        let threshold: Float = medium ? 0.2 : 0.3
        let confidence: Float = medium ? 0.45 : 0.55
        var values = probabilities, boxes = [CGRect]()
        var queue = [Int]()
        for seed in values.indices where values[seed] >= threshold {
            if boxes.count == 500 { break }
            var left = width, top = height, right = 0, bottom = 0, cursor = 0
            var sum: Float = 0
            queue.removeAll(keepingCapacity: true)
            queue.append(seed)
            values[seed] = -values[seed]
            while cursor < queue.count {
                let index = queue[cursor], x = index % width, y = index / width
                sum -= values[index]
                left = min(left, x)
                top = min(top, y)
                right = max(right, x + 1)
                bottom = max(bottom, y + 1)
                for neighbor in [index - width, index + width, index - 1, index + 1] {
                    if values.indices.contains(neighbor), abs(neighbor % width - x) <= 1, values[neighbor] >= threshold {
                        queue.append(neighbor)
                        values[neighbor] = -values[neighbor]
                    }
                }
                cursor += 1
            }
            guard queue.count >= 10, sum / Float(queue.count) >= confidence, bottom - top >= 2 else { continue }
            let pad = CGFloat(bottom - top) * (medium ? 0.7 : 0.65)
            let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
                .insetBy(dx: -pad, dy: -pad)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            boxes.append(rect.applying(CGAffineTransform(scaleX: 1 / CGFloat(width), y: 1 / CGFloat(height))))
        }
        return boxes
    }

    func scan(_ image: CGImage, frame: CGRect, isolation: isolated (any Actor)? = #isolation) async throws -> [BoardSearchIndex.Entry] {
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        try SearchModel.checkPower()
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let regions = try await LocalInferenceGate.recognition(.background, isolation: isolation) {
            try SearchModel.checkPower()
            try self.restoreIfNeeded()
            if self.detector == nil {
                if self.verifyDetectorOnOpen { try self.verifyLocal(self.detectorAsset) }
                self.detector = try NoteOCRSession(path: self.detectorAsset.url.path)
                self.verifyDetectorOnOpen = false
            }
            guard let detector = self.detector else { throw SearchModelError.invalid }
            let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
            func dim(_ n: Int) -> Int { max(32, Int((CGFloat(n) * scale / 32).rounded()) * 32) }
            let w = dim(image.width), h = dim(image.height)
            return try autoreleasepool {
                // The detector still materializes a mutable map for flood-fill.
                let scores = try self.run(image, region: area, width: w, height: h, detect: true, session: detector)
                let map = scores.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                return Self.regions(map, width: w, height: h, medium: self.model == .quality)
            }
        }
        var output = [BoardSearchIndex.Entry]()
        for box in regions {
            try await LocalWorkScheduler.shared.checkpoint(.recognition)
            let crop = box.applying(CGAffineTransform(scaleX: area.width, y: area.height))
            let line = try await LocalInferenceGate.recognition(.background, isolation: isolation) {
                try SearchModel.checkPower()
                try self.restoreIfNeeded()
                return try autoreleasepool { try self.read(image, region: crop) }
            }
            guard !line.text.isEmpty else { continue }
            let point = CGPoint(x: frame.minX + box.midX * frame.width, y: frame.minY + box.midY * frame.height)
            output.append(.init(text: line.text, label: searchText("图片"), point: point, alternatives: line.alternatives))
        }
        return output
    }
}
