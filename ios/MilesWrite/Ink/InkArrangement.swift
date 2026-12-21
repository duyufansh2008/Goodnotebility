import PencilKit
import SwiftUI

/// Translate whole glyphs or lines without rebuilding pressure samples or recording anchors.
struct InkArrangement {
    enum Mode: String, CaseIterable, Identifiable {
        case lines = "行对齐", spacing = "字间距", table = "表格", arrows = "箭头吸附", geometry = "图形修正"
        var id: String { rawValue }
    }

    struct Group {
        var ids: [Int]
        var box: CGRect
        mutating func include(_ group: Group) {
            ids.append(contentsOf: group.ids)
            box = box.union(group.box)
        }
    }

    let source: PKDrawing
    let rows: [Group]
    let height: CGFloat
    let members: [String: String]

    init(_ source: PKDrawing, groups: [String: String]) {
        self.source = source
        members = groups
        var units: [String: Group] = [:]
        for (index, stroke) in source.strokes.enumerated() {
            let key = groups[stroke.groupKey] ?? stroke.groupKey
            let part = Group(ids: [index], box: stroke.renderBounds)
            if units[key] != nil { units[key]?.include(part) } else { units[key] = part }
        }
        let heights = units.values.map { $0.box.height }.sorted()
        let scale = heights.isEmpty ? 1 : max(1, heights[heights.count * 3 / 4])
        height = scale
        var result = [Group]()
        for unit in units.values.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = result.last, unit.box.midY - last.box.midY < scale * 0.69 {
                result[result.count - 1].include(unit)
            } else { result.append(unit) }
        }
        rows = result
    }

    private static func correctShape(_ stroke: PKStroke) -> PKStroke {
        guard stroke.mask == nil || stroke.hasMilesFootprint, stroke.path.count <= 8192 else { return stroke }
        let path = stroke.path
        let samples = path.map {
            InkSample(point: $0.location.applying(stroke.transform), time: $0.timeOffset,
                      force: $0.force, altitude: $0.altitude, azimuth: $0.azimuth, roll: 0)
        }
        guard let shape = InkModel.fitShape(samples, zoom: 1), let last = path.last else { return stroke }
        if let mask = stroke.mask {
            // Erasing changes only the mask. Never rebuild a full path when the
            // original contact area (including its edges) is no longer visible.
            let footprint = InkModel.footprint(path) { point in
                (point.location, InkModel.Nib(rx: point.size.width / 2, ry: point.size.height / 2, angle: point.azimuth))
            }.normalized(using: .winding)
            guard footprint.subtracting(mask.cgPath).isEmpty else { return stroke }
        }
        var vertices = shape.vertices
        if shape.kind == .square || shape.kind == .rectangle {
            vertices = vertices.flatMap { [$0, $0, $0] }
        }
        let points: [PKStrokePoint] = vertices.enumerated().map { i, location in
            let t = Double(i) / Double(max(1, vertices.count - 1))
            let sample = path[Int(t * Double(path.count - 1))]
            return PKStrokePoint(location: location, timeOffset: last.timeOffset * t,
                                 size: sample.size, opacity: sample.opacity, force: sample.force,
                                 azimuth: sample.azimuth, altitude: sample.altitude)
        }
        return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: path.creationDate))
    }

    func arranged(_ mode: Mode, factor: CGFloat) -> PKDrawing {
        var strokes = source.strokes
        func translate(_ unit: Group, x: CGFloat, y: CGFloat) {
            for i in unit.ids {
                let previous = strokes[i].transform
                strokes[i].transform = previous.concatenating(CGAffineTransform(translationX: x, y: y))
            }
        }
        if mode == .geometry {
            return PKDrawing(strokes: strokes.map(Self.correctShape))
        }
        if mode == .arrows {
            // Use the longest segment as shaft. Rotate the complete arrow,
            // including both tips, about its tail to the nearest 45° axis.
            guard let shaft = strokes.max(by: {
                hypot($0.renderBounds.width, $0.renderBounds.height) < hypot($1.renderBounds.width, $1.renderBounds.height)
            }), let first = shaft.path.first, let last = shaft.path.last else { return source }
            let a = first.location.applying(shaft.transform), b = last.location.applying(shaft.transform)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let snap = (angle / (.pi / 4)).rounded() * (.pi / 4)
            let rotation = CGAffineTransform(translationX: -a.x, y: -a.y)
                .concatenating(CGAffineTransform(rotationAngle: snap - angle))
                .concatenating(CGAffineTransform(translationX: a.x, y: a.y))
            for i in strokes.indices {
                let original = strokes[i].transform
                strokes[i].transform = original.concatenating(rotation)
            }
            return PKDrawing(strokes: strokes)
        }
        let left = source.bounds.minX
        var top = source.bounds.minY
        var columns = [CGFloat]()
        var grid = [[Group]]()
        for row in rows {
            var cells = [Group]()
            let combined = Dictionary(grouping: row.ids) { index in
                let key = strokes[index].groupKey
                return members[key] ?? key
            }
            let units = combined.values.map { ids in
                Group(ids: ids, box: ids.reduce(CGRect.null) { $0.union(strokes[$1].renderBounds) })
            }
            for part in units.sorted(by: { $0.box.minX < $1.box.minX }) {
                let gap = height * (mode == .table ? 0.65 : 0.09)
                if let last = cells.last, part.box.minX <= last.box.maxX + gap {
                    cells[cells.count - 1].include(part)
                } else { cells.append(part) }
            }
            for (i, cell) in cells.enumerated() {
                if columns.count == i { columns.append(cell.box.width) }
                else { columns[i] = max(columns[i], cell.box.width) }
            }
            grid.append(cells)
        }
        for (i, row) in rows.enumerated() {
            if mode == .lines {
                translate(row, x: left - row.box.minX, y: top - row.box.minY)
            } else {
                var x = mode == .table ? left : row.box.minX
                for (column, cell) in grid[i].enumerated() {
                    let y = mode == .table ? top - row.box.minY : 0
                    translate(cell, x: x - cell.box.minX, y: y)
                    x += mode == .table ? columns[column] + factor * height : cell.box.width + factor * height * 0.22
                }
            }
            top += row.box.height + height * factor * 0.45
        }
        return PKDrawing(strokes: strokes)
    }
}

struct TidySelection: View {
    let layout: InkArrangement
    let apply: (PKDrawing) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = InkArrangement.Mode.lines
    @State private var spacing: CGFloat = 1
    @State private var preview: UIImage?
    @State private var original = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Picker("整理方式", selection: $mode) {
                    ForEach(InkArrangement.Mode.allCases) { item in
                        Text(LocalizedStringKey(item.rawValue)).tag(item)
                    }
                }.pickerStyle(.menu).font(.headline)
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: .infinity)
                        .accessibilityLabel(original ? Text("原始笔迹") : Text("整理预览", tableName: "Canvas"))
                } else { ProgressView().frame(maxHeight: .infinity) }
                if mode != .arrows && mode != .geometry {
                    Slider(value: $spacing, in: 0.2...2.5, step: 0.1).accessibilityLabel(Text("间距", tableName: "Canvas"))
                }
                Toggle("查看原始笔迹", isOn: $original)
                Text("只整理圈选笔迹，应用后可一次撤销。", tableName: "Canvas")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(20).frame(maxWidth: 620)
            .navigationTitle("智能整理").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        apply(layout.arranged(mode, factor: spacing))
                        dismiss()
                    }.disabled(original || preview == nil)
                }
            }
            .task(id: "\(mode.rawValue)-\(spacing)-\(original)") {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                let next = layout.arranged(mode, factor: spacing)
                let box = layout.source.bounds.union(next.bounds).insetBy(dx: -8, dy: -8)
                preview = (original ? layout.source : next).image(from: box, scale: min(4, 1250 / max(box.width, box.height)))
            }
        }
    }
}
