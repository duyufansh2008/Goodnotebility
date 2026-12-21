import Foundation
import PencilKit

extension BoardSearchIndex {
    struct Line {
        var bounds: CGRect
        var strokes: [PKStroke]
        var last: TimeInterval
        var digest: String?
    }

    /// One pass over saved ink. Its buckets never escape into the workspace cache.
    /// Rows stay in insertion order so future strokes may still join an earlier line.
    struct LineGrouping {
        private(set) var rows: [Line]
        // Keep only local candidates in the hot loop. Large strokes use a
        // separate bucket so widely spaced rows do not degenerate into a scan.
        private var buckets = [Int: Set<Int>](), tall = Set<Int>()

        init(rows: [Line] = []) {
            self.rows = rows
            for i in rows.indices { register(i, rows[i].bounds) }
        }

        private func range(_ rect: CGRect) -> ClosedRange<Int>? {
            let radius = max(rect.height, min(192, rect.width * 0.8))
            guard radius < 512, abs(rect.midY) < 1e9 else { return nil }
            return Int(floor((rect.midY - radius) / 96))...Int(floor((rect.midY + radius) / 96))
        }

        private mutating func register(_ i: Int, _ bounds: CGRect) {
            guard let range = range(bounds) else { tall.insert(i); return }
            for cell in range { buckets[cell, default: []].insert(i) }
        }

        mutating func append(_ stroke: PKStroke) {
            let b = stroke.renderBounds
            guard b.midX.isFinite, b.midY.isFinite, b.width > 0, b.height > 0 else { return }
            let time = stroke.path.creationDate.timeIntervalSinceReferenceDate
            let last = time + (stroke.path.last?.timeOffset ?? 0)
            var best: Int?, cost = CGFloat.infinity
            var nearby = tall
            if let range = range(b) {
                for cell in range { if let ids = buckets[cell] { nearby.formUnion(ids) } }
            } else { nearby = Set(rows.indices) }
            for i in nearby.sorted(by: >) {
                let a = rows[i].bounds, h = max(a.height, b.height)
                let gap = max(0, b.minX - a.maxX, a.minX - b.maxX)
                let dy = abs(b.midY - a.midY)
                let recent = abs(time - rows[i].last) < 1.3
                // Two horizontal bars of an equals sign or 二 can be only a
                // pen width high. Use their common width to join that pair.
                let bars = recent && gap == 0 && dy < min(a.width, b.width) * 0.75
                    && a.width > a.height && b.width > b.height && a.width < b.width * 2
                if !bars && (dy > h * 0.53 || gap > h * (recent ? 1.15 : 0.82)) { continue }
                if !bars && a.union(b).width > h * 18 { continue }
                let score = (dy + gap) / h + (recent ? 0 : 0.12)
                if score < cost { best = i; cost = score }
                if score < 0.1 { break }
            }
            if let i = best {
                rows[i].bounds = rows[i].bounds.union(b)
                rows[i].strokes.append(stroke)
                rows[i].last = last
                rows[i].digest = nil
                register(i, rows[i].bounds)
            } else {
                register(rows.count, b)
                rows.append(Line(bounds: b, strokes: [stroke], last: last))
            }
        }

        mutating func computeDigest(at index: Int) {
            rows[index].digest = Self.lineDigest(rows[index].strokes)
        }

        // A PKDrawing archive contains document identity and is not a stable
        // fingerprint for the same line. Hash geometry and the visible ink.
        private static func lineDigest(_ strokes: [PKStroke]) -> String {
            var buffer = Data()
            func add(_ value: Double) {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { buffer.append(contentsOf: $0) }
            }
            for stroke in strokes {
                buffer.append(contentsOf: String(describing: stroke.ink.inkType).utf8)
                buffer.append(0)
                let t = stroke.transform
                for n in [t.a, t.b, t.c, t.d, t.tx, t.ty] { add(Double(n)) }
                add(Double(stroke.randomSeed))
                add(stroke.path.creationDate.timeIntervalSinceReferenceDate)
                add(Double(stroke.path.count))
                for point in stroke.path {
                    add(Double(point.location.x))
                    add(Double(point.location.y))
                    add(Double(point.size.width))
                    add(Double(point.size.height))
                    add(Double(point.opacity))
                    add(Double(point.force))
                    add(Double(point.azimuth))
                    add(Double(point.altitude))
                    add(point.timeOffset)
                }
                if let mask = InkCorrections.maskDigest(stroke) { buffer.append(contentsOf: mask.utf8) }
                let spans = stroke.mask == nil ? [] : stroke.maskedPathRanges
                add(Double(spans.count))
                for span in spans {
                    add(Double(span.lowerBound))
                    add(Double(span.upperBound))
                }
            }
            return SearchStore.hash(buffer)
        }

        func orderedLines() -> [Line] {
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
            ordered += band.sorted { $0.bounds.minX < $1.bounds.minX }
            var merged = [Line]()
            for line in ordered {
                if let previous = merged.last {
                    let a = previous.bounds, b = line.bounds, height = max(a.height, b.height)
                    let gap = b.minX - a.maxX
                    if abs(a.midY - b.midY) < height * 0.3, gap >= -height * 0.15, gap < height * 1.18,
                       min(a.height, b.height) > height * 0.48, a.union(b).width < height * 20 {
                        let strokes = (previous.strokes + line.strokes).sorted { $0.path.creationDate < $1.path.creationDate }
                        merged[merged.count - 1] = Line(bounds: a.union(b), strokes: strokes,
                                                         last: max(previous.last, line.last), digest: Self.lineDigest(strokes))
                        continue
                    }
                }
                merged.append(line)
            }
            return merged
        }
    }
}
