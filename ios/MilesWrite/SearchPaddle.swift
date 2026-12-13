import CryptoKit
import OnnxRuntimeBindings
import PencilKit

/// Confined to the BoardSearchIndex actor. Like search-ocr.ts, keep separate sessions
/// for detection and recognition. Pre-segmented ink never needs to load the image detector.
final class PaddleSearch {
    let model: SearchModel
    private var detector: ORTSession?
    private let detectorPath: String
    private let options: ORTSessionOptions
    private let recognizer: ORTSession
    private let reviewer: ORTSession?
    private let temporal: SearchTemporal?
    private let dictionary: [String]
    private let environment: ORTEnv
    private let lineCache = NSCache<NSData, Reading>()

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
        let needed = model == .temporal ? 5 : (model == .quality ? 4 : 3)
        guard files.count == needed else { throw SearchModelError.invalid }
        self.model = model
        temporal = model == .temporal ? try SearchTemporal(hanzi: files[3].url, notation: files[4].url) : nil
        let env = try ORTEnv(loggingLevel: .error)
        environment = env
        let options = try ORTSessionOptions()
        self.options = options
        try options.setIntraOpNumThreads(2)
        try options.setGraphOptimizationLevel(.all)
        dictionary = try JSONDecoder().decode([String].self, from: Data(contentsOf: files[0].url))
        detectorPath = files[1].url.path
        recognizer = try ORTSession(env: env, modelPath: files[2].url.path, sessionOptions: options)
        try SearchModel.checkPower()
        reviewer = model == .quality ? try ORTSession(env: env, modelPath: files[3].url.path, sessionOptions: options) : nil
        lineCache.countLimit = 2500
    }

    private func run(_ image: CGImage, region: CGRect, width: Int, height: Int, detect: Bool,
                     session: ORTSession) throws -> [Float] {
        try SearchModel.checkPower()
        let tensorWidth = detect ? width : max(320, width)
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
                for col in 0..<width {
                    floats[dst + col] = (Float(bytes[src + 4 * col]) / 255 - mean) / scale
                }
            }
        }
        guard let input = try session.inputNames().first, let name = try session.outputNames().first else {
            throw SearchModelError.invalid
        }
        let shape: [NSNumber] = [1, 3, NSNumber(value: height), NSNumber(value: tensorWidth)]
        let tensor = try ORTValue(tensorData: data, elementType: .float, shape: shape)
        let outputs = try session.run(withInputs: [input: tensor], outputNames: [name], runOptions: nil)
        guard let value = outputs[name] else { throw SearchModelError.invalid }
        let info = try value.tensorTypeAndShapeInfo()
        let bytesOut = try value.tensorData()
        let count = bytesOut.length / MemoryLayout<Float>.stride
        guard info.elementType == .float, count > 0,
              detect ? count == height * width : info.shape.last?.intValue == dictionary.count else {
            throw SearchModelError.invalid
        }
        let base = bytesOut.bytes.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: base, count: count))
    }

    static func decode(_ values: [Float], dictionary: [String]) throws -> (String, [String]) {
        let result = try candidate(values, dictionary: dictionary)
        return (result.text, result.alternatives)
    }

    private static func candidate(_ values: [Float], dictionary: [String]) throws -> Reading {
        let classes = dictionary.count
        guard classes > 1, values.count % classes == 0 else { throw SearchModelError.invalid }
        var tokens = [String](), choices = [(Int, String)](), previous = -1
        var sum: Float = 0
        for offset in stride(from: 0, to: values.count, by: classes) {
            var best = 0, second = 0
            for index in 1..<classes {
                if values[offset + index] > values[offset + best] {
                    second = best
                    best = index
                } else if second == best || values[offset + index] > values[offset + second] {
                    second = index
                }
            }
            if best > 0 && best != previous {
                if second > 0 && values[offset + second] > 0.12 && choices.count < 4 {
                    choices.append((tokens.count, dictionary[second]))
                }
                tokens.append(dictionary[best])
                sum += values[offset + best]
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

    private func read(_ image: CGImage, region: CGRect) throws -> Reading {
        let width = Int(min(1280, max(1, ceil(48 * region.width / region.height))))
        func recognize(_ session: ORTSession) throws -> Reading {
            try autoreleasepool {
                let scores = try run(image, region: region, width: width, height: 48, detect: false, session: session)
                return try Self.candidate(scores, dictionary: dictionary)
            }
        }
        let primary = try recognize(recognizer)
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

    func scan(_ image: CGImage, frame: CGRect) throws -> [BoardSearchIndex.Entry] {
        try SearchModel.checkPower()
        if detector == nil {
            detector = try ORTSession(env: environment, modelPath: detectorPath, sessionOptions: options)
        }
        guard let detector else { throw SearchModelError.invalid }
        let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
        func dim(_ n: Int) -> Int { max(32, Int((CGFloat(n) * scale / 32).rounded()) * 32) }
        let w = dim(image.width), h = dim(image.height)
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let regions = try autoreleasepool {
            Self.regions(try run(image, region: area, width: w, height: h, detect: true, session: detector),
                         width: w, height: h, medium: model == .quality)
        }
        var output = [BoardSearchIndex.Entry]()
        for box in regions {
            let crop = box.applying(CGAffineTransform(scaleX: area.width, y: area.height))
            let line = try autoreleasepool { try read(image, region: crop) }
            guard !line.text.isEmpty else { continue }
            let point = CGPoint(x: frame.minX + box.midX * frame.width, y: frame.minY + box.midY * frame.height)
            output.append(.init(text: line.text, label: searchText("图片"), point: point, alternatives: line.alternatives))
        }
        return output
    }

    struct Line {
        var bounds: CGRect
        var strokes: [PKStroke]
        var last: TimeInterval
    }

    static func lines(_ drawing: PKDrawing, notation: Bool = false) throws -> [Line] {
        var rows = [Line]()
        for stroke in drawing.strokes {
            try SearchModel.checkPower()
            let b = stroke.renderBounds
            guard b.midX.isFinite, b.midY.isFinite, b.width > 0, b.height > 0 else { continue }
            let time = stroke.path.creationDate.timeIntervalSinceReferenceDate
            let last = time + (stroke.path.last?.timeOffset ?? 0)
            var best: Int?, cost = CGFloat.infinity
            for i in rows.indices.reversed() {
                let a = rows[i].bounds, h = max(a.height, b.height)
                let gap = max(0, b.minX - a.maxX, a.minX - b.maxX)
                let dy = abs(b.midY - a.midY)
                let recent = abs(time - rows[i].last) < 1.3
                // Two horizontal bars of an equals sign or 二 can be only a
                // pen width high. Use their common width to join that pair.
                let bars = notation && recent && gap == 0 && dy < min(a.width, b.width) * 0.75
                    && a.width > a.height && b.width > b.height && a.width < b.width * 2
                if !bars && (dy > h * 0.53 || gap > h * (recent ? 1.1 : 0.52)) { continue }
                if !bars && a.union(b).width > h * 18 { continue }
                let score = (dy + gap) / h + (recent ? 0 : 0.12)
                if score < cost { best = i; cost = score }
                if score < 0.1 { break }
            }
            if let i = best {
                rows[i].bounds = rows[i].bounds.union(b)
                rows[i].strokes.append(stroke)
                rows[i].last = last
            } else {
                rows.append(Line(bounds: b, strokes: [stroke], last: last))
            }
        }
        if notation {
            // Partition rows into horizontal bands before ordering expressions
            // inside a band from left to right (ascenders may differ).
            let sorted = rows.sorted { $0.bounds.midY < $1.bounds.midY }
            var ordered = [Line](), band = [Line]()
            for row in sorted {
                if let anchor = band.first,
                   row.bounds.midY - anchor.bounds.midY > 0.45 * max(anchor.bounds.height, row.bounds.height) {
                    ordered += band.sorted { $0.bounds.minX < $1.bounds.minX }
                    band.removeAll(keepingCapacity: true)
                }
                band.append(row)
            }
            return ordered + band.sorted { $0.bounds.minX < $1.bounds.minX }
        }
        return rows.sorted {
            $0.bounds.minY == $1.bounds.minY ? $0.bounds.minX < $1.bounds.minX : $0.bounds.minY < $1.bounds.minY
        }
    }

    func recognizeInk(_ drawing: PKDrawing, mode: SearchTemporal.Mode = .mixed,
                      trainer: InkTrainer? = nil, editing: Bool = false) throws -> [BoardSearchIndex.Entry] {
        var output = [BoardSearchIndex.Entry]()
        for row in try Self.lines(drawing, notation: temporal != nil) {
            try SearchModel.checkPower()
            let line: Reading? = try autoreleasepool {
                let ink = PKDrawing(strokes: row.strokes)
                let key = Data(SHA256.hash(data: ink.dataRepresentation())) as NSData
                if let hit = lineCache.object(forKey: key) { return hit }
                let scale = min(96 / row.bounds.height, 1920 / row.bounds.width)
                let region = row.bounds.insetBy(dx: -2 / scale, dy: -2 / scale)
                guard let image = ink.image(from: region, scale: scale).cgImage,
                      let (bitmap, crop) = Self.blackInk(image) else { return nil }
                let reading = try read(bitmap, region: crop)
                lineCache.setObject(reading, forKey: key)
                return reading
            }
            let point = CGPoint(x: row.bounds.midX, y: row.bounds.midY)
            if let temporal {
                let fusion = try temporal.fuse(row, image: line?.text ?? "", confidence: line?.confidence ?? 0,
                                               mode: mode, personal: trainer?.initial ?? InkCorrections(), trainer: trainer)
                guard !fusion.text.isEmpty else { continue }
                let choices = fusion.alternatives + (line?.alternatives ?? [])
                output.append(.init(text: fusion.text, label: searchText("手写"), point: point,
                                    alternatives: choices, signatures: editing ? fusion.signatures : []))
                continue
            }
            guard let line, !line.text.isEmpty else { continue }
            output.append(.init(text: line.text, label: searchText("手写"), point: point, alternatives: line.alternatives))
        }
        return output
    }

    private static func blackInk(_ image: CGImage) -> (CGImage, CGRect)? {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var left = w, right = 0, top = h, bottom = 0
        for index in 0..<(w * h) {
            let offset = index * 4
            pixels[offset] = 0
            pixels[offset + 1] = 0
            pixels[offset + 2] = 0
            if pixels[offset + 3] > 25 {
                let x = index % w, y = index / w
                left = min(left, x)
                right = max(right, x + 1)
                top = min(top, y)
                bottom = max(bottom, y + 1)
            }
        }
        guard right > left, bottom > top, let output = context.makeImage() else { return nil }
        let padding = max(2, CGFloat(bottom - top) * 0.07)
        let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        return (output, rect.insetBy(dx: -padding, dy: -padding))
    }
}
