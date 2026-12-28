import SwiftUI

/// Fixed once per installation, before Library creates the default guest index.
enum TutorialLaunch {
    static let key = "nativeTutorial.firstOffer"
    enum State: String { case pending, seen, established }

    static func prepare(defaults: UserDefaults, root: URL) -> State {
        #if DEBUG && targetEnvironment(simulator)
        // Set the persistent domain once. An argument-domain override would hide didShow's write.
        if defaults === UserDefaults.standard, ProcessInfo.processInfo.arguments.contains("--reset-tutorial-offer") {
            defaults.set(State.pending.rawValue, forKey: key)
            defaults.removeObject(forKey: TutorialBookmark.key)
            defaults.removeObject(forKey: "nativePrivacyNoticeSeen")
        }
        #endif
        if let raw = defaults.string(forKey: key), let saved = State(rawValue: raw) { return saved }
        // The index is written even for an older, empty install. Never open a notebook
        // or enumerate an account folder just to decide whether to offer help.
        let earlier = defaults.bool(forKey: "nativePrivacyNoticeSeen")
            || defaults.object(forKey: "deviceEvents.v1") != nil
            || hasLibrary(at: root)
        let result: State = earlier ? .established : .pending
        defaults.set(result.rawValue, forKey: key)
        return result
    }

    private static func hasLibrary(at root: URL) -> Bool {
        ["Library.json", "Notebook.mwpk", "Workspaces"].contains {
            FileManager.default.fileExists(atPath: root.appending(path: $0).path)
        }
    }

    static func configureInitialInput(offer: State, isPhone: Bool, defaults: UserDefaults, root: URL, domain: String?) {
        // A pending tutorial can survive an interrupted first launch, so still
        // check for a library before writing either setting on a new phone.
        guard offer == .pending, isPhone, !hasLibrary(at: root) else { return }
        // Registered fallback values are not explicit choices. Read the application
        // domain only for the fresh phone that may actually need these defaults.
        let saved = domain.flatMap { defaults.persistentDomain(forName: $0) }
        for key in ["fingerDrawing", "practiceFinger"] where saved?[key] == nil {
            defaults.set(true, forKey: key)
        }
    }

    static func didShow(defaults: UserDefaults) {
        defaults.set(State.seen.rawValue, forKey: key)
    }
}

enum TutorialChapter: Int, CaseIterable, Identifiable {
    // These IDs are also stored locally as lesson bookmarks; never repurpose an ID.
    case write = 0, markup = 1, revisit = 2, find = 3, keep = 4
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .write: "把第一笔写在纸上"
        case .markup: "直接写在讲义上"
        case .revisit: "把这道题留给下次复习"
        case .find: "用一个词找回那页笔记"
        case .keep: "留一份还能接着写的副本"
        }
    }
    var instructions: String {
        switch self {
        case .write: "在书架点「新建笔记本」，然后选笔写起来。新 iPhone 可直接用手指写；iPad 或其他设备可在笔的选项中开启「用手指写字」。"
        case .markup: "在笔记的文件面板点「导入文件（可拖入 PDF 或图片）」，选一份 PDF。多页 PDF 可按页写进笔记，也可在导入选项里选「保留整份作一份讲义」，方便从阅读器分享原件。"
        case .revisit: "用套索圈住手写题目，点「收进题目本」。可以留在原页继续写，或点「查看」打开刚收录的题。"
        case .find: "点首页的放大镜，输入笔记里打过的一个词。点搜索结果，就能回到它所在的位置。"
        case .keep: "点「保存可编辑备份」并保存到「文件」，或在「更多操作」选「备份到文件夹（含 iCloud Drive）」。以后点「从备份恢复为副本」，原笔记不会被覆盖。"
        }
    }
    var extraTitle: String {
        switch self {
        case .write: "怎么移动纸面？"
        case .markup: "怎么把批注发给同学？"
        case .revisit: "想看当时的解法？"
        case .find: "手写内容也能找吗？"
        case .keep: "还能怎么记课堂笔记？"
        }
    }
    var extra: String {
        switch self {
        case .write: "用手指书写时，两指移动纸面。只用 Apple Pencil 写字时，一指移动纸面。两种模式都能捏合缩放。"
        case .markup: "交整份分页笔记时选「分享整本 PDF」。只分享一份讲义的批注时，选好讲义，再分享它的批注 PDF。"
        case .revisit: "在题目本的复习卡点「回到原题」，看原笔记里的上下文。看完点「返回刚才的题卡」继续复习。"
        case .find: "可以。在「设置 → 识别与搜索」打开「手写搜索」。本机完成识别后，搜关键词就能找到相应的笔迹。"
        case .keep: "需要回听时，可在「录音与转写设置」里设置录音。配置好助教后，也能圈选笔迹提问。发送给外部 AI 前，应用会先说明哪些内容需要发出。"
        }
    }
}

/// Local help progress only: no account, notebook, or permission state is recorded.
enum TutorialBookmark {
    static let key = "nativeTutorial.bookmark.v1"

    static func start(firstVisit: Bool, defaults: UserDefaults) -> TutorialChapter {
        guard !firstVisit, let id = defaults.object(forKey: key) as? Int else { return .write }
        return TutorialChapter(rawValue: id) ?? .write
    }

    static func save(_ chapter: TutorialChapter, defaults: UserDefaults) {
        if chapter == .write {
            clear(defaults: defaults)
        } else {
            defaults.set(chapter.rawValue, forKey: key)
        }
    }

    static func clear(defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }
}

/// The bookshelf owns this offer: it cannot put a sheet over a deep link, a locked
/// workspace or the student's first stroke. Neither showing help nor closing it
/// changes AI authorization, cloud settings, or the last lesson bookmark.
struct TutorialShelfOffer: View {
    @AppStorage(TutorialLaunch.key) private var offer = TutorialLaunch.State.established.rawValue
    @AppStorage("nativePrivacyNoticeSeen") private var privacySeen = false
    @State private var keepOfferVisible = false
    @State private var opensGuide = false

    var body: some View {
        let firstVisit = keepOfferVisible || offer == TutorialLaunch.State.pending.rawValue
        if firstVisit || !privacySeen {
            Group {
                if !privacySeen {
                    TutorialPrivacyNotice(acknowledge: {
                        // Acknowledging privacy dismisses only the notice. Keep the
                        // tutorial entry available for the rest of this visit.
                        privacySeen = true
                    }, openGuide: firstVisit ? { opensGuide = true } : nil)
                } else if firstVisit {
                    HStack(spacing: 8) {
                        Image(systemName: "book").foregroundStyle(.secondary)
                        Button(settingText("使用教程")) { opensGuide = true }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("tutorial-shelf-open")
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 15))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tutorial-offer")
                }
            }
            .onAppear {
                guard offer == TutorialLaunch.State.pending.rawValue else { return }
                // Persist display only once the shelf is visible. Hold the entry in place
                // for this visit even though future launches must not offer it again.
                keepOfferVisible = true
                TutorialLaunch.didShow(defaults: .standard)
            }
            .sheet(isPresented: $opensGuide, onDismiss: { keepOfferVisible = false }) {
                SettingsTutorial(firstVisit: true)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

struct TutorialPrivacyNotice: View {
    var acknowledge: (() -> Void)?
    var openGuide: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("本机笔记与隐私", systemImage: "hand.raised")
                .font(.subheadline.weight(.semibold))
            Text("无需登录即可写笔记。如果提供云端同步，你可以选择是否开启。发给外部 AI 前会说明并征求同意。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let openGuide {
                Button(action: openGuide) {
                    Label(settingText("使用教程"), systemImage: "book")
                        .frame(minHeight: 44)
                }.buttonStyle(.borderless).accessibilityIdentifier("tutorial-shelf-open")
            }
            HStack {
                Link(settingText("查看隐私权政策"), destination: URL(string: "https://miles.bar/write/Privacy")!)
                    .frame(minHeight: 44)
                Spacer()
                if let acknowledge {
                    Button("知道了", action: acknowledge).frame(minHeight: 44)
                }
            }.font(.subheadline)
        }.padding(.horizontal, 14).padding(.top, 10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 15))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tutorial-privacy")
    }
}

/// Shared by the first visit and Settings → About. All examples are synthetic.
struct SettingsTutorial: View {
    let firstVisit: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @AppStorage("lowPower") private var lowPower = false
    @State private var current: TutorialChapter
    @AccessibilityFocusState private var focusedTitle: TutorialChapter?

    init(firstVisit: Bool = false) {
        self.firstVisit = firstVisit
        _current = State(initialValue: TutorialBookmark.start(firstVisit: firstVisit, defaults: .standard))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(settingText("使用教程")).font(.headline)
                Spacer()
                Button(settingText(firstVisit ? "跳过教程" : "关闭")) { dismiss() }
                    .frame(minHeight: 44).accessibilityIdentifier("tutorial-close")
            }.padding(.horizontal).padding(.top, 6)
            TabView(selection: $current) {
                ForEach(TutorialChapter.allCases) { chapter in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(verbatim: "\(chapter.rawValue + 1) / \(TutorialChapter.allCases.count)")
                                .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary)
                            Text(settingText(chapter.title)).font(.title.bold())
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityFocused($focusedTitle, equals: chapter)
                            Text(settingText(chapter.instructions)).font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                            if firstVisit && chapter == .write { TutorialPrivacyNotice() }
                            TutorialIllustration(chapter: chapter, play: current == chapter && scene == .active && !reduced && !lowPower)
                                .aspectRatio(380.0 / 218.0, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                                .accessibilityHidden(true)
                            DisclosureGroup(settingText(chapter.extraTitle)) {
                                Text(settingText(chapter.extra)).frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                            }.padding(.vertical, 8)
                        }.frame(maxWidth: 512, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 12)
                            .frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize).tag(chapter)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 12) {
                Button { advance(-1) } label: {
                    Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel(settingText("上一步")).disabled(current == .write)
                    .accessibilityIdentifier("tutorial-previous")
                Spacer()
                Button {
                    if current == .keep {
                        TutorialBookmark.clear(defaults: .standard)
                        dismiss()
                    } else { advance(1) }
                } label: {
                    Text(settingText(current == .keep ? (firstVisit ? "去我的画板" : "完成") : "下一步"))
                        .font(.headline).frame(minHeight: 36).padding(.horizontal, 10)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .accessibilityIdentifier("tutorial-next")
            }.padding(.horizontal).padding(.vertical, 5)
        }
        .frame(maxWidth: 680).frame(maxWidth: .infinity)
        .onChange(of: current) { _, chapter in
            TutorialBookmark.save(chapter, defaults: .standard)
            focusedTitle = chapter
        }
    }

    private func advance(_ delta: Int) {
        guard let chapter = TutorialChapter(rawValue: current.rawValue + delta) else { return }
        withAnimation(reduced || lowPower ? nil : .easeInOut(duration: 0.24)) { current = chapter }
    }
}

/// A finite sequence, not a display link. Offscreen/background/reduced-motion
/// pages show the finished frame and never schedule a looping animation.
private struct TutorialIllustration: View {
    let chapter: TutorialChapter
    let play: Bool
    @State private var progress: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 380, proxy.size.height / 218)
            Group {
                if play {
                    TutorialDrawing(chapter: chapter, progress: progress)
                } else {
                    TutorialDrawing(chapter: chapter, progress: 1)
                }
            }
            .frame(width: 380, height: 218)
            .scaleEffect(scale, anchor: .topLeading)
        }
        .environment(\.colorScheme, .light)
        .task(id: play) {
            guard play else { return }
            var reset = Transaction(); reset.disablesAnimations = true
            withTransaction(reset) { progress = 0 }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: 2.0)) { progress = 1 }
        }
    }
}

// Interpolate the timeline itself, rather than animating only layer endpoints:
// each stroke finishes before the result appears. The static frame tells the same story.
private struct TutorialDrawing: View, Animatable {
    let chapter: TutorialChapter
    // SwiftUI may read or update the interpolation value outside the main actor.
    // The witness touches only this scalar on the current copy, not View state.
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat { get { progress } set { progress = newValue } }
    private let ink = Color(red: 0.11, green: 0.26, blue: 0.53)
    private let accent = Color(red: 0.24, green: 0.69, blue: 0.55)

    private func beat(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let t = min(1, max(0, (progress - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
    var body: some View {
        ZStack {
            LinearGradient(colors: [.init(red: 0.89, green: 0.93, blue: 0.97), .init(red: 0.94, green: 0.96, blue: 0.94)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch chapter {
            case .write: handwriting
            case .markup: handout
            case .revisit: review
            case .find: search
            case .keep: backup
            }
        }.clipped()
    }
    private var page: some View {
        RoundedRectangle(cornerRadius: 9).fill(.white)
            .shadow(color: ink.opacity(0.14), radius: 6, x: 1, y: 4)
            .overlay {
                VStack(spacing: 14) {
                    ForEach(0..<6, id: \.self) { _ in Rectangle().fill(ink.opacity(0.09)).frame(height: 1) }
                }.padding(.horizontal, 14)
            }
    }
    private var equation: some View {
        Text(verbatim: "2x + 3 = 11").font(.system(size: 23, design: .serif)).italic().foregroundStyle(ink)
    }
    private func seal(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white).frame(width: 44, height: 44).background(ink, in: Circle())
    }
    private var handwriting: some View {
        ZStack {
            page.frame(width: 243, height: 160).rotationEffect(.degrees(-3))
            Path { p in
                p.move(to: CGPoint(x: 94, y: 122))
                p.addCurve(to: CGPoint(x: 133, y: 106), control1: CGPoint(x: 117, y: 111), control2: CGPoint(x: 145, y: 52))
                p.addCurve(to: CGPoint(x: 163, y: 112), control1: CGPoint(x: 109, y: 150), control2: CGPoint(x: 146, y: 133))
                p.addQuadCurve(to: CGPoint(x: 188, y: 112), control: CGPoint(x: 175, y: 88))
                p.addQuadCurve(to: CGPoint(x: 224, y: 104), control: CGPoint(x: 184, y: 132))
                p.addQuadCurve(to: CGPoint(x: 264, y: 106), control: CGPoint(x: 232, y: 128))
            }.trim(from: 0, to: beat(0, 0.68)).stroke(ink, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            Path { p in
                p.move(to: CGPoint(x: 97, y: 145))
                p.addQuadCurve(to: CGPoint(x: 251, y: 137), control: CGPoint(x: 176, y: 143))
            }.trim(from: 0, to: beat(0.65, 0.97)).stroke(accent.opacity(0.66), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            seal("pencil.tip").offset(x: 111, y: -61)
        }
    }
    private var handout: some View {
        ZStack {
            page.frame(width: 164, height: 173).rotationEffect(.degrees(-5)).offset(x: -8, y: 3)
            ZStack {
                page
                Text(verbatim: "PDF").font(.caption.bold()).foregroundStyle(ink).offset(x: -54, y: -61)
                equation.offset(y: -12)
                Path { p in p.move(to: .init(x: 18, y: 81)); p.addQuadCurve(to: .init(x: 142, y: 81), control: .init(x: 75, y: 85)) }
                    .trim(from: 0, to: beat(0.15, 0.7)).stroke(accent.opacity(0.7), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                Text(verbatim: "x = 4").font(.system(size: 21, design: .serif)).italic().foregroundStyle(ink)
                    .offset(x: 13, y: 30).opacity(Double(beat(0.62, 1)))
            }.frame(width: 164, height: 173).rotationEffect(.degrees(2 - Double(beat(0, 0.4)) * 2))
            seal("highlighter").offset(x: 86, y: 59)
        }
    }
    private var review: some View {
        let transfer = beat(0.45, 0.95)
        return ZStack {
            ZStack {
                page
                equation
                Ellipse().trim(from: 0, to: beat(0, 0.48))
                    .stroke(ink, style: StrokeStyle(lineWidth: 2, dash: [5, 4])).frame(width: 130, height: 49)
                    .rotationEffect(.degrees(-6))
            }.frame(width: 151, height: 121).rotationEffect(.degrees(-5)).offset(x: -71, y: -9)
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.white).shadow(color: ink.opacity(0.16), radius: 4, y: 3)
                VStack(spacing: 10) {
                    Image(systemName: "book.pages").font(.title2)
                    equation
                    Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(accent)
                }
            }.foregroundStyle(ink).frame(width: 142, height: 111)
                .rotationEffect(.degrees(3)).offset(x: 52 + transfer * 27, y: 22 - transfer * 12)
                .opacity(Double(transfer))
        }
    }
    private var search: some View {
        let found = beat(0.41, 0.9)
        return VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass")
                Text(verbatim: "H₂O").font(.headline.monospaced()).opacity(Double(beat(0, 0.35)))
                Spacer()
            }.foregroundStyle(ink).padding(12).frame(width: 219).background(.white, in: Capsule())
            HStack(spacing: 16) {
                Image(systemName: "doc.text").font(.largeTitle)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "H₂O").font(.headline).padding(.horizontal, 4)
                        .background(accent.opacity(Double(found) * 0.34), in: RoundedRectangle(cornerRadius: 3))
                    Capsule().fill(ink.opacity(0.22)).frame(width: 91, height: 4)
                }
                Image(systemName: "chevron.forward")
            }.foregroundStyle(ink).padding(15).background(.white, in: RoundedRectangle(cornerRadius: 12))
                .offset(y: (1 - found) * 12).opacity(Double(found))
        }
    }
    private var backup: some View {
        let out = beat(0, 0.52), back = beat(0.51, 1)
        return ZStack {
            page.frame(width: 111, height: 140).rotationEffect(.degrees(-7)).offset(x: -82)
            Image(systemName: "pencil.and.scribble").font(.largeTitle).foregroundStyle(ink).offset(x: -82)
            Path { p in
                p.move(to: CGPoint(x: 152, y: 81))
                p.addQuadCurve(to: CGPoint(x: 229, y: 81), control: CGPoint(x: 195, y: 44))
            }.trim(from: 0, to: out).stroke(ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [4, 4]))
            VStack(spacing: 5) {
                Image(systemName: "doc.fill").font(.system(size: 43)).foregroundStyle(ink)
                Text(verbatim: ".mwpk").font(.callout.monospaced().bold()).foregroundStyle(ink)
            }.offset(x: 77, y: -13).opacity(Double(out))
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward")
                Image(systemName: "square.and.pencil")
            }.font(.body.weight(.semibold)).foregroundStyle(.white).padding(8)
                .background(ink, in: Capsule()).offset(x: 67, y: 56).opacity(Double(back))
        }
    }
}
