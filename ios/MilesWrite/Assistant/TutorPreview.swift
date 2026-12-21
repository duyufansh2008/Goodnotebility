import PencilKit
import SwiftUI

/// An overlay, never part of the board hierarchy exported to the model.
@MainActor
final class TutorGhost {
    private var layers = [(UIView,CGRect)]()
    func clear() {
        for (view,_) in layers { view.removeFromSuperview() }
        layers = []
    }

    func show(_ parts: [TutorPart], in board: CanvasController) {
        clear()
        guard board.isViewLoaded, !board.isFocused else { return }
        var pixels: CGFloat = 0
        func add(_ view: UIView, _ box: CGRect) {
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.alpha = 0.83
            board.view.addSubview(view)
            layers.append((view,box))
        }
        for part in parts {
            if part.changesOriginal || part.step.action == .select || part.step.action == .newPage {
                let frame = UIView()
                let tint: UIColor = part.changesOriginal ? .systemRed : .systemIndigo
                frame.layer.borderColor = tint.cgColor
                frame.layer.borderWidth = 1.5
                frame.layer.cornerRadius = 6
                frame.backgroundColor = tint.withAlphaComponent(0.1)
                add(frame,part.replaces?.canvasBounds ?? part.region)
            }
            if !part.ink.isEmpty {
                let ink = PKDrawing(strokes:part.ink)
                let box = ink.bounds.insetBy(dx:-3,dy:-3)
                let scale = min(2,1100/max(box.width,box.height))
                pixels += box.width*box.height*scale*scale
                if pixels < 7000000 {
                    add(UIImageView(image:ink.image(from:box,scale:scale)),box)
                } else {
                    let boxView = UIView()
                    boxView.layer.borderWidth = 1
                    boxView.layer.borderColor = UIColor.systemIndigo.cgColor
                    add(boxView,box)
                }
            }
            for block in part.objects {
                if let bytes = block.data, let image = UIImage(data:bytes) {
                    add(UIImageView(image:image),block.canvasBounds)
                } else {
                    let label = UILabel()
                    label.text = block.text.isEmpty ? block.title : block.text
                    label.numberOfLines = 0
                    label.backgroundColor = .secondarySystemBackground
                    label.layer.cornerRadius = 8
                    label.clipsToBounds = true
                    label.tag = Int(block.size)
                    add(label,block.frame)
                }
            }
        }
        position(in:board)
    }

    func position(in board: CanvasController) {
        guard !layers.isEmpty else { return }
        let visible = board.visible, z = board.canvas.zoomScale
        for (view,box) in layers {
            view.isHidden = board.isFocused || !box.intersects(visible)
            if view.isHidden { continue }
            view.frame = CGRect(x:(box.minX-visible.minX)*z,y:(box.minY-visible.minY)*z,width:box.width*z,height:box.height*z)
            if let label = view as? UILabel { label.font = .systemFont(ofSize:max(4,CGFloat(label.tag)*z)) }
        }
    }
}

extension TutorStep.Action {
    var title: String { NSLocalizedString(titleKey,comment:"") }
    var titleKey: String {
        let names: [Self:String] = [
            .highlight:"荧光笔",.circle:"圈注",.underline:"下划线",.double:"双下划线",.wave:"波浪线",.dash:"虚线",
            .line:"直线",.arrow:"箭头",.brace:"大括号",.rectangle:"矩形",.triangle:"三角形",.path:"自由曲线",
            .handwriting:"手写",.text:"文字",.sheet:"表格",.graph:"数学作图",.flow:"流程图",.mindmap:"思维导图",
            .timeline:"时间轴",.chart:"柱状图",.flashcard:"翻卡",.move:"移动",.scale:"缩放",.rotate:"旋转",
            .copy:"复制",.erase:"擦除",.group:"组合",.ungroup:"取消组合",.align:"行对齐",.spacing:"字间距",
            .table:"表格对齐",.straighten:"图形修正",.snap:"箭头吸附",.newPage:"添加新页",.select:"套索",.recolor:"更改颜色"
        ]
        return names[self] ?? rawValue
    }
}

extension TutorTurn {
    // Older turns also saved a rendered caption in the language in use at
    // creation. Regenerate it from the action IDs when opening the history.
    var localizedReport: String? {
        guard let steps = nativeSteps, !steps.isEmpty else { return nativeReport }
        return steps.map { $0.action.title }.joined(separator:" → ")
    }
}

struct TutorPreview: View {
    let draft: TutorDraft
    @Binding var count: Int
    let apply: () -> Void
    let dismiss: () -> Void
    let locate: () -> Void
    let read: (String) -> Void
    @State private var confirming = false

    var body: some View {
        let shown = draft.parts.prefix(count)
        let changing = shown.contains(where:\.changesOriginal)
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("画板预览",systemImage:"pencil.and.outline").font(.headline)
                Spacer()
                Button("定位",systemImage:"scope",action:locate).labelStyle(.iconOnly)
                Button("放弃",action:dismiss)
            }
            if let current = shown.last {
                HStack {
                    if draft.parts.count > 1 {
                        Button("上一步",systemImage:"chevron.left") { count -= 1 }.disabled(count <= 1)
                        Text("\(count) / \(draft.parts.count)").monospacedDigit()
                        Button("下一步",systemImage:"chevron.right") { count += 1 }.disabled(count >= draft.parts.count)
                    }
                    Text(verbatim:current.step.action.title).font(.subheadline.bold())
                    Spacer()
                    Button("朗读这一步",systemImage:"speaker.wave.2") {
                        read(current.step.action.title + " " + current.step.value)
                    }.disabled(current.step.value.hasPrefix("{") || current.step.value.hasPrefix("["))
                }.labelStyle(.iconOnly)
                if [.text,.handwriting,.flow,.timeline,.mindmap,.flashcard].contains(current.step.action) {
                    Text(verbatim:current.step.value).lineLimit(5)
                } else if let sheet = current.objects.first, sheet.kind == .sheet {
                    BlockContent(block:sheet).frame(height:150)
                } else if !current.ink.isEmpty {
                    let ink = PKDrawing(strokes:current.ink)
                    let box = ink.bounds.insetBy(dx:-6,dy:-6)
                    let scale = min(2,900/max(box.width,box.height))
                    Image(uiImage:ink.image(from:box,scale:scale)).resizable().scaledToFit().frame(maxHeight:136)
                }
            }
            if changing { Label("将修改红框内的原稿",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            Button {
                if changing { confirming = true } else { apply() }
            } label: {
                Text(LocalizedStringKey(count == draft.parts.count ? "应用到画板" : "应用到这一步")).frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent)
        }
        .padding(14).background(.thinMaterial,in:RoundedRectangle(cornerRadius:18))
        .confirmationDialog("确认修改原稿？",isPresented:$confirming) {
            Button("确认修改",role:.destructive,action:apply)
            Button("取消",role:.cancel) {}
        }
    }
}

struct TutorNotebookStyle: Codable {
    var course = ""
    var accent = "#D33232"
    var alphabet = [String:[[CGPoint]]]()
    static func load(_ key: String) -> Self {
        let url = TutorMemory.location("style:"+key)
        guard let bytes = try? Data(contentsOf:url), let value = try? PropertyListDecoder().decode(Self.self,from:bytes) else { return Self() }
        return value
    }
    func save(_ key: String) throws {
        guard course.utf16.count <= 400, TutorWorkspace.safe(course), alphabet.count <= 128 else { throw TutorError() }
        let url = TutorMemory.location("style:"+key)
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try PropertyListEncoder().encode(self).write(to:url,options:[.atomic,.completeFileProtection])
    }

    mutating func learn(_ character: String, _ ink: PKDrawing) throws {
        let b = ink.bounds
        guard character.count == 1, !character.tutorTrim.isEmpty, (1...32).contains(ink.strokes.count),
              b.width > 1, b.height > 1 else { throw TutorError("请只圈选并填写一个字符。", table: "Assistant") }
        var paths = [[CGPoint]]()
        for stroke in ink.strokes where !stroke.path.isEmpty {
            for range in stroke.visibleCenterline {
                guard paths.count < 48 else { throw TutorError() }
                let end = min(CGFloat(stroke.path.count-1),range.upperBound), start = max(0,range.lowerBound)
                guard end >= start else { continue }
                let n = max(1,min(96,Int(ceil(end-start))))
                var points = [CGPoint]()
                for i in 0...n {
                    let point = stroke.path.interpolatedPoint(at:min(end,start+(end-start)*CGFloat(i)/CGFloat(n))).location.applying(stroke.transform)
                    points.append(CGPoint(x:(point.x-b.minX)/b.width,y:(point.y-b.minY)/b.height))
                }
                paths.append(points)
            }
        }
        guard !paths.isEmpty else { throw TutorError() }
        alphabet[character] = paths
    }
}
