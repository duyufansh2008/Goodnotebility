import SwiftUI

struct BrushPalette: View {
    @ObservedObject var board: CanvasController
    @Binding var finger: Bool
    let width: CGFloat
    private var tool: Instrument { board.instrument }
    private var size: Binding<CGFloat> {
        switch tool {
        case .marker: return $board.tools.marker
        case .eraser: return $board.tools.eraser
        case .text: return Binding(get: { board.tools.textSize ?? 20 }, set: { board.tools.textSize = $0 })
        default: return $board.tools.pen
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
        case .marker: return $board.tools.markerColor
        case .text: return Binding(get: { board.tools.textColor ?? "#282828" }, set: { board.tools.textColor = $0 })
        default: return $board.tools.penColor
        }
    }
    private var swatches: [String] {
        [tool == .pen ? "#000000" : "#282828", "#265ebb", "#c84549", "#39805b", "#f1d53c", "#885abc"]
    }
    private func dismiss() { board.palette = false }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            let w = min(38, max(3, size.wrappedValue))
            Group {
                if tool == .text { Text("字").font(.system(size: w)) }
                else if tool == .marker {
                    Capsule().frame(width: w, height: w * 0.42).rotationEffect(.degrees(Double(board.tools.angle)))
                } else if tool == .eraser { Circle().stroke().frame(width: w, height: w) }
                else { Circle().frame(width: w, height: w) }
            }
            .foregroundStyle(Color(board.tools.color(tool, on: board.paper)))
            .frame(width: 44, height: 44).deskMaterial().padding(.top, 7)
            VStack(spacing: 0) {
                Slider(value: size, in: limits, step: tool == .pen ? 0.1 : 1) {
                    Text("粗细")
                } onEditingChanged: { if !$0 { dismiss() } }
                .frame(height: 48)
                if tool != .eraser {
                    Divider()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                        ForEach(Array(swatches.enumerated()), id: \.offset) { i, color in
                            Button {
                                ink.wrappedValue = color
                                dismiss()
                            } label: {
                                Circle().fill(Color(UIColor(inkHex: color))).frame(width: 20, height: 20)
                                    .padding(4).overlay(Circle().stroke(ink.wrappedValue.lowercased() == color ? Color.secondary : .clear, lineWidth: 2))
                                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                            }.accessibilityLabel(Text(LocalizedStringKey(["黑", "蓝", "红", "绿", "黄", "紫"][i])))
                        }
                        ColorPicker("自选颜色", selection: Binding(get: { Color(UIColor(inkHex: ink.wrappedValue)) },
                            set: { ink.wrappedValue = UIColor($0).inkHex }), supportsOpacity: false).labelsHidden()
                    }
                }
                if tool == .pen {
                    Divider()
                    Toggle("手指书写", isOn: $finger).font(.system(size: 13)).fixedSize().frame(height: 46)
                        .accessibilityIdentifier("finger-input")
                        .onChange(of: finger) { _, _ in dismiss() }
                } else if tool == .marker {
                    Divider()
                    HStack {
                        DeskIcon("angle")
                        Slider(value: $board.tools.angle, in: 0...180, step: 1) { Text("荧光笔角度") }
                            onEditingChanged: { if !$0 { dismiss() } }
                    }.frame(height: 44)
                } else if tool == .eraser {
                    Toggle("整笔擦除", isOn: $board.tools.byStroke).font(.caption).frame(height: 44)
                        .onChange(of: board.tools.byStroke) { _, _ in dismiss() }
                }
            }.padding(10).frame(width: width).deskGlass(radius: 24)
        }.accessibilityIdentifier("brush-palette")
    }
}
