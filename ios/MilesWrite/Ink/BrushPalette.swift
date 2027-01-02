import SwiftUI

// The dock and palette share the actual stored colors. Paper appearance
// affects only the preview, never the selected or serialized ink.
enum BrushSwatch: String, CaseIterable {
    case black, blue, red, green, yellow, purple

    static func quick(tool: Instrument, pinned: String) -> [Self] {
        guard tool == .pen, let favorite = Self(rawValue:pinned), favorite != .black else {
            return tool == .marker ? [.yellow, .green, .purple] : [.black, .blue, .red]
        }
        return [.black, favorite, favorite == .red ? .blue : .red]
    }

    var label: LocalizedStringKey {
        switch self {
        case .black: "黑"
        case .blue: "蓝"
        case .red: "红"
        case .green: "绿"
        case .yellow: "黄"
        case .purple: "紫"
        }
    }

    func hex(for tool: Instrument) -> String {
        switch self {
        case .black: tool == .pen ? "#000000" : "#282828"
        case .blue: "#265ebb"
        case .red: "#c84549"
        case .green: "#39805b"
        case .yellow: "#f1d53c"
        case .purple: "#885abc"
        }
    }

    func sample(for tool: Instrument, on paper: Paper, selected: Bool) -> some View {
        let hex = hex(for: tool)
        return Circle().fill(Color(UIColor { traits in
            Paper.displayInk(UIColor(inkHex: hex), dark: paper.isDark(in: traits))
        }))
        .frame(width: 20, height: 20)
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.24), lineWidth: 1))
        .padding(4)
        .overlay(Circle().stroke(selected ? Color.primary : .clear, lineWidth: 2))
        .accessibilityHidden(true)
    }
}

struct BrushPalette: View {
    @ObservedObject var board: CanvasController
    @Binding var finger: Bool
    let width: CGFloat

    private var ruler: Binding<Bool>? {
        guard board.instrument == .pen || board.instrument == .marker || board.canvas.isRulerActive else { return nil }
        return Binding(get: { board.canvas.isRulerActive }, set: { enabled in
            // A stale control from another tool must not switch the instrument.
            guard !enabled || board.instrument == .pen || board.instrument == .marker else { return }
            board.setRuler(enabled)
        })
    }

    var body: some View {
        // Always observe the settling edge, even when the controller guard denies a change.
        let busy = board.inkControls.busy
        InkPalette(settings: $board.tools, finger: $finger, tool: board.instrument,
                   paper: board.paper, width: width, supportsStrokeErase: true, continuous: true,
                   ruler: ruler, rulerAvailable: board.canToggleRuler && !busy) {
            board.palette = false
        }
    }
}

struct InkPalette: View {
    @State private var chooseColor = false
    @Binding var settings: ToolSettings
    @Binding var finger: Bool
    let tool: Instrument
    let paper: Paper
    let width: CGFloat
    let supportsStrokeErase: Bool
    @AppStorage("desk.quickPen") private var quickPen = ""
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    var continuous = false
    // The Journal palette has no CanvasController ruler; omit the control.
    var ruler: Binding<Bool>? = nil
    var rulerAvailable = true
    let dismiss: () -> Void

    private var size: Binding<CGFloat> {
        switch tool {
        case .marker: return $settings.marker
        case .eraser: return $settings.eraser
        case .text: return Binding(get: { settings.textSize ?? 20 }, set: { settings.textSize = $0 })
        default: return $settings.pen
        }
    }
    private var limits: ClosedRange<CGFloat> {
        switch tool {
        case .marker: return 3...48
        case .eraser: return 4...80
        case .text: return 10...72
        default: return 0.6...18
        }
    }
    private var ink: Binding<String> {
        switch tool {
        case .marker: return $settings.markerColor
        case .text: return Binding(get: { settings.textColor ?? "#282828" }, set: { settings.textColor = $0 })
        default: return $settings.penColor
        }
    }
    var body: some View {
        ViewThatFits(in: .vertical) {
            controls.fixedSize(horizontal: false, vertical: true)
            ScrollView { controls }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(width: width).deskGlass(radius: 24)
        .accessibilityElement(children: .contain).accessibilityIdentifier("brush-palette")
        .accessibilityAction(.escape) { dismiss() }
    }

    private var preview: some View {
        let w = min(36, max(3, size.wrappedValue))
        return Group {
            if tool == .text { Text("字", tableName: "Canvas").font(.system(size: w)) }
            else if tool == .marker {
                Capsule().frame(width: w, height: w * 0.42).rotationEffect(.degrees(Double(settings.angle)))
            } else if tool == .eraser { Circle().stroke().frame(width: w, height: w) }
            else { Circle().frame(width: w, height: w) }
        }
        .foregroundStyle(tool == .eraser ? Color(paper.foreground) : Color(settings.color(tool, on: paper)))
        .frame(width: 44, height: 44)
        .background(Color(paper.background), in: Circle())
        .overlay(Circle().strokeBorder(.secondary.opacity(0.3)))
        .accessibilityHidden(true)
    }

    // Snap the stored value, leaving the track continuous. Discrete system
    // sliders draw a second band of closely spaced tick marks on iPadOS.
    private func snapped(_ source: Binding<CGFloat>, step: CGFloat) -> Binding<CGFloat> {
        Binding(get: { source.wrappedValue }, set: { source.wrappedValue = ($0 / step).rounded() * step })
    }

    private var angle: some View {
        VStack(spacing:0) {
            Divider()
            HStack {
                DeskIcon("angle")
                Slider(value: snapped($settings.angle, step: 1), in: 0...180) {
                    Text("荧光笔角度", tableName: "Canvas")
                } onEditingChanged: { if !$0 && !continuous { dismiss() } }
            }.frame(height: 44)
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if tool == .pen, continuous, DeskPenSlot.usesCompatibilityStyle(settings.style) {
                Button {
                    settings.style = DeskPenSlot.pencilStyle
                } label: {
                    Label { Text("切换为铅笔", tableName: "Canvas") } icon: { Image(systemName: "pencil") }
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("brush-use-pencil")
                Divider()
            }
            if tool != .eraser || !supportsStrokeErase || !settings.byStroke {
                HStack(spacing: 10) {
                    preview
                    Slider(value: snapped(size, step: tool == .pen ? 0.1 : 1), in: limits) {
                        Text("粗细", tableName: "Canvas")
                    } onEditingChanged: { if !$0 && !continuous { dismiss() } }
                    .frame(height: 48)
                    .accessibilityValue(Text(Double(size.wrappedValue), format: .number.precision(.fractionLength(0...1))))
                }.padding(.bottom, 4)
            }
            if tool != .eraser {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: width >= 196 ? 4 : 3), spacing: 0) {
                    ForEach(BrushSwatch.allCases, id: \.self) { swatch in
                        let color = swatch.hex(for: tool)
                        let selected = ink.wrappedValue.lowercased() == color
                        Button {
                            if !selected { ink.wrappedValue = color }
                            if !continuous { dismiss() }
                        } label: {
                            VStack(spacing:0) {
                                swatch.sample(for: tool, on: paper, selected: selected)
                                if differentiate { Text(swatch.label).font(.caption) }
                            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel(Text(swatch.label))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Button { chooseColor = true } label: {
                        DeskIcon("palette", size: 20).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("自选颜色")
                    .popover(isPresented: $chooseColor) {
                        ColorPicker("自选颜色", selection: Binding(get: { Color(UIColor(inkHex: ink.wrappedValue)) },
                            set: { ink.wrappedValue = UIColor($0).inkHex }), supportsOpacity: false)
                            .padding(18).frame(width: 212)
                            .presentationCompactAdaptation(.popover)
                    }
                    .onChange(of: chooseColor) { _, open in if !open && !continuous { dismiss() } }
                    if continuous && tool == .pen {
                        let swatch = BrushSwatch.allCases.first { $0.hex(for:tool) == ink.wrappedValue.lowercased() }
                        let pinned = swatch?.rawValue == quickPen
                        Button { quickPen = pinned ? "" : (swatch?.rawValue ?? "") } label: {
                            Image(systemName:pinned ? "pin.fill" : "pin").frame(width:44,height:44)
                        }
                        .disabled(swatch == nil || swatch == .black)
                        .accessibilityLabel(pinned ? Text("恢复默认快捷色",tableName:"Canvas") : Text("固定为第二个快捷色",tableName:"Canvas"))
                        .help(pinned ? Text("恢复默认快捷色",tableName:"Canvas") : Text("固定为第二个快捷色",tableName:"Canvas"))
                    }
                }
            }
            if tool == .pen {
                Divider()
                Toggle(isOn: $finger) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("用手指写字", tableName: "Canvas")
                        Text(LocalizedStringKey(finger ? "双指移动画布" : "单指移动画布"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 46)
                    .accessibilityIdentifier("finger-input")
                    .onChange(of: finger) { _, _ in dismiss() }
            } else if tool == .marker {
                if #available(iOS 26, *) { angle }
                else if !continuous { angle }
            } else if tool == .eraser && supportsStrokeErase {
                Toggle("整笔擦除", isOn: $settings.byStroke).font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                    .accessibilityIdentifier("brush-eraser-by-stroke")
                    .onChange(of: settings.byStroke) { _, _ in if !continuous { dismiss() } }
            }
            if let ruler {
                Divider()
                Toggle("直尺", isOn: ruler)
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                    .accessibilityIdentifier("brush-ruler")
                    .disabled(!rulerAvailable)
            }
        }
    }
}
