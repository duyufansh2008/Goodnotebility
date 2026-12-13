import SwiftUI

/// Also usable from the home view, without assuming there is a signed-in account.
struct SettingsTutorial: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("lowPower") private var lowPower = false
    @State private var current = 0
    private static let steps = [
        ("写下第一笔", "选择右侧的铅笔或荧光笔，直接用 Apple Pencil 书写。再次点按画笔，调整颜色和粗细。左下角可以撤销和重做。"),
        ("在画板上移动", "单指平移，双指缩放。想用手指直接写，在画笔设置中打开「单指书写」，再用双指移动画面。"),
        ("在资料上批注", "从「文档」导入 PDF、图片、Word 或 PowerPoint。放好资料后就可以在画板上圈画。打开 PDF 还能按页批注。"),
        ("边写边问", "点按放大镜，用画板上的公式或图向助教提问。查看将要发送的画面后，再决定是否发送。解答可以加入画板。"),
        ("整理你的画板", "左上角可以切换或新建画板。在设置里可以重命名、移除画板、管理云端备份，也可以重看这份教程。")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(settingText("使用教程")).font(.headline)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 42, height: 42)
                        .settingsGlass(lowPower: lowPower)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settingText("关闭"))
                .accessibilityIdentifier("tutorial-close")
            }.padding(.vertical, 12)
            TabView(selection: $current) {
                ForEach(Self.steps.indices, id: \.self) { index in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            TutorialIllustration(index: index, animate: index == current && !reduced && !lowPower)
                                .aspectRatio(380 / 246, contentMode: .fit)
                                .frame(maxWidth: 520)
                                .clipShape(RoundedRectangle(cornerRadius: 22))
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                            Text(settingText(Self.steps[index].0))
                                .font(.largeTitle.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text(settingText(Self.steps[index].1))
                                .font(.body).foregroundStyle(.secondary)
                                .lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 12)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack {
                Button { go(current - 1) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44).settingsGlass(lowPower: lowPower)
                }
                .disabled(current == 0)
                .opacity(current == 0 ? 0.3 : 1)
                .accessibilityLabel(settingText("上一步"))
                Spacer()
                HStack(spacing: 5) {
                    ForEach(Self.steps.indices, id: \.self) { index in
                        Capsule().fill(index == current ? Color.accentColor : Color.secondary.opacity(0.24))
                            .frame(width: index == current ? 20 : 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(current + 1) / \(Self.steps.count)")
                Spacer()
                Button { go(current + 1) } label: {
                    Text(settingText(current == Self.steps.count - 1 ? "开始书写" : "下一步"))
                        .font(.headline).foregroundStyle(.white).padding(.horizontal, 22)
                        .frame(minHeight: 46)
                        .settingsGlass(lowPower: lowPower, tinted: true)
                }
                .accessibilityIdentifier("tutorial-next")
            }.buttonStyle(.plain).padding(.vertical, 16)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: 680)
    }

    private func go(_ page: Int) {
        if page >= Self.steps.count { dismiss() }
        else if page >= 0 { withAnimation(reduced ? nil : .easeInOut(duration: 0.27)) { current = page } }
    }
}

private struct TutorialIllustration: View {
    let index: Int
    let animate: Bool
    @State private var progress: CGFloat = 0
    private var phase: CGFloat { animate ? progress : 1 }
    private let blue = Color(red: 0.15, green: 0.33, blue: 0.70)
    private let green = Color(red: 0.41, green: 0.87, blue: 0.71)

    var body: some View {
        GeometryReader { proxy in
            let factor = min(proxy.size.width / 380, proxy.size.height / 246)
            ZStack {
                SwiftUI.Canvas { context, _ in
                    for x in stride(from: 10, through: 379, by: 19) {
                        for y in stride(from: 9, through: 245, by: 19) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(.gray.opacity(0.3)))
                        }
                    }
                }
                switch index {
                case 0: pen
                case 1: panAndZoom
                case 2: document
                case 3: question
                default: notebooks
                }
            }
            .frame(width: 380, height: 246)
            .background(Color(red: 0.948, green: 0.958, blue: 0.977))
            .scaleEffect(factor, anchor: .topLeading)
        }
        .environment(\.colorScheme, .light)
        .task(id: animate) {
            progress = 0
            guard animate else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 1.65)) { progress = 1 }
        }
    }

    private var pen: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 70, y: 148))
                path.addCurve(to: CGPoint(x: 112, y: 145), control1: CGPoint(x: 86, y: 69), control2: CGPoint(x: 91, y: 71))
                path.addCurve(to: CGPoint(x: 159, y: 77), control1: CGPoint(x: 128, y: 184), control2: CGPoint(x: 151, y: 132))
                path.addCurve(to: CGPoint(x: 207, y: 124), control1: CGPoint(x: 170, y: 164), control2: CGPoint(x: 186, y: 167))
                path.addCurve(to: CGPoint(x: 268, y: 124), control1: CGPoint(x: 224, y: 89), control2: CGPoint(x: 219, y: 184))
                path.addCurve(to: CGPoint(x: 327, y: 106), control1: CGPoint(x: 289, y: 93), control2: CGPoint(x: 279, y: 152))
            }.trim(from: 0, to: min(phase * 1.5, 1)).stroke(blue, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            Path { path in
                path.move(to: CGPoint(x: 135, y: 178))
                path.addQuadCurve(to: CGPoint(x: 312, y: 169), control: CGPoint(x: 213, y: 163))
            }.trim(from: 0, to: max(0, phase * 3 - 2)).stroke(green, style: StrokeStyle(lineWidth: 15, lineCap: .round))
            VStack(spacing: 12) {
                Image(systemName: "pencil.tip").foregroundStyle(blue)
                Image(systemName: "highlighter").foregroundStyle(.mint)
                Image(systemName: "eraser").foregroundStyle(.secondary)
            }
            .font(.system(size: 18, weight: .medium))
            .padding(11).background(.white, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 7, y: 3).offset(x: 156)
        }
    }

    private var panAndZoom: some View {
        ZStack {
            Text("A = πr²").italic().font(.system(size: 36, weight: .medium, design: .serif))
                .foregroundStyle(blue).scaleEffect(0.85 + phase * 0.6).offset(x: -37 + phase * 50, y: 18 - phase * 26)
            ForEach([-1, 1], id: \.self) { sign in
                Circle().fill(blue.opacity(0.16)).overlay { Circle().stroke(blue.opacity(0.6), lineWidth: 1.6) }
                    .frame(width: 36, height: 36)
                    .offset(x: CGFloat(sign) * (44 + phase * 75), y: CGFloat(sign) * (10 + phase * 47))
            }
            HStack { Image(systemName: "arrow.up.left.and.arrow.down.right"); TutorialZoom(value: 85 + phase * 60) }
                .font(.callout.monospacedDigit()).padding(9).background(.white, in: Capsule()).offset(y: 88)
        }
    }

    private var document: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("PDF").font(.headline.bold()).foregroundStyle(.red)
                ForEach(0..<5, id: \.self) { n in
                    Capsule().fill(Color.gray.opacity(0.28)).frame(width: n == 2 ? 111 : 151, height: 6)
                }
            }
            .padding(28).background(.white, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.1), radius: 9, y: 6)
            Ellipse().trim(from: 0, to: phase).stroke(blue, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 142, height: 37).rotationEffect(.degrees(-5)).offset(x: -18, y: 17)
        }.rotationEffect(.degrees(-4))
    }

    private var question: some View {
        VStack(spacing: 22) {
            HStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                Text("2x + 3 = 11").font(.system(size: 28, weight: .medium, design: .serif))
            }.foregroundStyle(blue)
            HStack(spacing: 14) {
                Text("2x = 8").foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                Text("x = 4").foregroundStyle(blue)
            }
            .font(.title2.weight(.medium)).padding(18)
            .background(.white, in: RoundedRectangle(cornerRadius: 20))
            .opacity(phase).offset(y: 12 * (1 - phase))
        }
    }

    private var notebooks: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { n in
                let offset = CGFloat(n - 1)
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "book.closed.fill").font(.title2)
                    Text(String(format: "%02d", n + 1)).font(.system(size: 30, weight: .medium, design: .rounded))
                }
                .frame(width: 91, height: 128)
                .foregroundStyle(n == 2 ? Color.white : blue)
                .background(n == 2 ? blue : .white, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 5)
                .rotationEffect(.degrees(Double(offset * phase * 9)))
                .offset(x: offset * phase * 95, y: abs(offset) * 8)
            }
        }
    }
}

// Draw a single value for each frame instead of cross-fading overlapping percentage labels.
private struct TutorialZoom: View, Animatable {
    var value: CGFloat
    var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }
    var body: some View {
        Text(verbatim: "\(Int(value.rounded()))%")
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
    }
}
