import SwiftUI

/// Keep the read-only and writing actions distinct. Both lead to review.
struct TutorPaperActions: View {
    let canRead: Bool
    let canWrite: Bool
    let read: () -> Void
    let write: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 18))
        layout {
            Button(action: read) {
                Label { Text("只问一页 PDF", tableName: "TutorSinglePDF") } icon: { Image(systemName: "doc.text.magnifyingglass") }
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(!canRead)
            if canWrite {
                Button(action: write) {
                    Label { Text("现场书写", tableName: "Assistant") } icon: { Image(systemName: "pencil.and.sparkles") }
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint(Text("先确认书写范围和接收方", tableName: "Assistant"))
                .accessibilityIdentifier("chat-writing-review")
            }
        }.font(.caption)
    }
}

struct TutorWritingConsent: View {
    let job: TutorWritingPlan
    let prior: TutorWritingProgress?
    let approve: (Bool,Bool,Bool) -> Void
    let chat: () -> Void
    let cancel: () -> Void
    @State private var localOnly = false
    @State private var all: Bool
    @State private var resume = true

    init(job:TutorWritingPlan, prior:TutorWritingProgress?, approve:@escaping (Bool,Bool,Bool) -> Void,
         chat:@escaping () -> Void, cancel:@escaping () -> Void) {
        self.job = job
        self.prior = prior
        self.approve = approve
        self.chat = chat
        self.cancel = cancel
        _all = State(initialValue:job.allByDefault)
    }

    var body: some View {
        let pages = job.ordered(all:all)
        let recipient = job.route.personal?.base.absoluteString ?? TutorRoute.managedRecipient
        let reusable = pages.contains { job.choices?.sources.contains($0.id) == true }
        let local = reusable && localOnly
        let resumable = prior?.complete == false && prior?.signature == TutorWritingProgress(plan:job,pages:pages,local:local).signature
        return ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Label {
                        Text("现场书写",tableName:"Assistant")
                    } icon: { Image(systemName:"pencil.and.sparkles") }
                    .foregroundStyle(.tint).font(.headline)
                    Spacer()
                    Button(action:cancel) { Image(systemName:"xmark").frame(width:44,height:44) }
                        .accessibilityLabel("取消")
                }
                Text(verbatim:job.input.question).lineLimit(4).padding(12)
                    .background(.quaternary,in:RoundedRectangle(cornerRadius:16))
                    .frame(maxWidth:.infinity,alignment:.trailing)
                Text("允许助教在这里书写吗？",tableName:"Assistant").font(.title2.bold())
                Text("助教将移动纸面并添加批注。保留原稿，落笔即暂停，可随时撤回。",tableName:"Assistant")
                Divider()
                HStack(spacing:12) {
                    if let image = job.screenshot {
                        Image(uiImage:image).resizable().scaledToFit().frame(width:72,height:72)
                            .clipShape(RoundedRectangle(cornerRadius:8)).accessibilityHidden(true)
                    }
                    Text(verbatim:job.title).font(.headline)
                }
                if job.pages.count > 1 {
                    Picker(selection:$all) {
                        Text("当前页",tableName:"Assistant").tag(false)
                        Text("全部所选页",tableName:"Assistant").tag(true)
                    } label: { Text("书写范围",tableName:"Assistant") }.pickerStyle(.segmented)
                }
                if job.screenshot == nil {
                    Text(verbatim:pages.map(\.number).sorted().map(String.init).joined(separator:", "))
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                if resumable { Toggle(isOn:$resume) { Text("跳过上次已处理的题目",tableName:"Assistant") } }
                if reusable {
                    Toggle(isOn:$localOnly) { Text("仅在本机沿用上次的选择题答案",tableName:"Assistant") }
                    Text("按题号和选项核对位置。无法匹配的题目留待核对。",tableName:"Assistant")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !local {
                    VStack(alignment:.leading,spacing:6) {
                        Text(verbatim:recipient+" · ≤ "+String(pages.count)+" ×")
                            .font(.subheadline.weight(.medium))
                        Text("需要补充时逐页发送提问与页面图像，每页一次。重试会再次请求，可能产生费用。",tableName:"Assistant")
                        if !job.history.isEmpty { Text("同时发送上一轮问题与回答。",tableName:"Assistant") }
                    }.foregroundStyle(.secondary).font(.footnote)
                }
                Button { approve(all,resumable && resume,local) } label: {
                    Text("允许这一次",tableName:"Assistant").frame(maxWidth:.infinity,minHeight:36)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("tutor-write-allow")
                Button(action:chat) {
                    Text("只在聊天里",tableName:"Assistant").frame(maxWidth:.infinity,minHeight:44)
                }.buttonStyle(.bordered)
            }.padding(22)
        }
        .deskGlass(radius:26)
        .accessibilityAction(.escape) { cancel() }
    }
}

/// A narrow pair of independent moving highlights keeps the center clear.
/// Neither the animation clock nor the glow participates in canvas hit tests.
private struct TutorEdgeLight: View {
    let quiet: Bool
    let writing: Bool
    @State private var spread: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private let colors: [Color] = [.cyan,.blue,.purple,.pink,.orange,.pink,.indigo,.cyan]

    var body: some View {
        let still = quiet || reduced
        let outline = RoundedRectangle(cornerRadius:24,style:.continuous)
        TimelineView(.animation(minimumInterval:1/24,paused:still)) { clock in
            let time = still ? 0 : clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:48)
            let gradient = AngularGradient(colors:colors,center:.center,angle:.degrees(15*time))
            ZStack {
                if !still {
                    outline.strokeBorder(gradient,lineWidth:writing ? 7:12).blur(radius:9)
                    outline.strokeBorder(AngularGradient(colors:[.clear,.cyan,.clear,.clear,.pink,.clear],
                        center:.center,angle:.degrees(-22.5*time)),lineWidth:8).blur(radius:4)
                }
                outline.strokeBorder(gradient,lineWidth:still ? 2:3.5)
                outline.strokeBorder(Color.white.opacity(scheme == .dark ? 0.4:0.72),lineWidth:1)
            }
            .mask {
                outline.trim(from:0,to:spread).stroke(style:StrokeStyle(lineWidth:62,lineCap:.round))
            }
        }
        .onAppear {
            if still { spread = 1 }
            else { withAnimation(.easeOut(duration:0.43)) { spread = 1 } }
        }
        .opacity(writing ? 0.69:0.94).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct TutorWritingControls: View {
    let session: TutorWritingSession
    let layout: DeskLayout
    let lowPower: Bool
    let blocked: Bool
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var ended: Bool { session.state == .finished || session.state == .stopped }

    var body: some View {
        let work = layout.work
        let narrow = work.width < 520
        ZStack(alignment:.topLeading) {
            if session.running && !blocked {
                TutorEdgeLight(quiet:lowPower || ProcessInfo.processInfo.isLowPowerModeEnabled,writing:!session.question.isEmpty)
                    .transition(.opacity)
            }
            if !blocked {
                VStack(spacing:6) {
                    if !session.error.isEmpty {
                        Text(verbatim:session.error).font(.footnote).foregroundStyle(.primary)
                            .lineLimit(3).padding(.horizontal,12).padding(.top,6)
                    }
                    HStack(spacing:narrow ? 0:8) {
                        Button {
                            session.pause()
                            details = true
                        } label: {
                            HStack(spacing:6) {
                                Image(systemName:"sparkles").foregroundStyle(.tint)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(verbatim:session.caption).font(.subheadline.weight(.medium)).lineLimit(1)
                                    HStack(spacing:5) {
                                        if !ended && session.pageCount > 1 {
                                            Text(verbatim:"\(min(session.pageCount,session.pageIndex+1))/\(session.pageCount)")
                                            if session.pageNumber > 0 && !narrow {
                                                Image(systemName:"doc")
                                                Text(verbatim:String(session.pageNumber))
                                            }
                                        }
                                        Image(systemName:"checkmark").font(.caption2)
                                        Text(verbatim:String(session.count))
                                        if !session.issues.isEmpty {
                                            Image(systemName:"exclamationmark.circle")
                                            Text(verbatim:String(session.issues.count))
                                        }
                                    }.monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName:"chevron.up").font(.caption2)
                            }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                        }.accessibilityIdentifier("tutor-write-progress")
                        Button { session.retract(all:false) } label: {
                            Image(systemName:"arrow.uturn.backward").frame(width:44,height:44)
                        }.disabled(session.count == 0).accessibilityLabel(Text("撤回上题",tableName:"Assistant"))
                        if !ended {
                            Button {
                                if session.running { session.pause() } else { session.run() }
                            } label: {
                                Image(systemName:session.running ? "pause.fill":"play.fill").frame(width:44,height:44)
                                    .foregroundStyle(.white).background(Color.accentColor,in:Circle())
                            }.accessibilityLabel(session.running ? Text("暂停书写",tableName:"Assistant") : Text("继续书写",tableName:"Assistant"))
                             .accessibilityIdentifier("tutor-write-pause")
                        }
                        Button {
                            if ended { session.close() } else { session.stop() }
                        } label: {
                            Image(systemName:ended ? "xmark":"stop.fill").frame(width:44,height:44)
                        }.accessibilityLabel(ended ? Text("关闭") : Text("停止书写",tableName:"Assistant"))
                         .accessibilityIdentifier("tutor-write-stop")
                    }
                }.padding(.horizontal,10).padding(.vertical,5)
                    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:28,style:.continuous))
                    .overlay(RoundedRectangle(cornerRadius:28).strokeBorder(.white.opacity(0.54),lineWidth:0.8))
                    .shadow(color:.black.opacity(0.13),radius:12,y:4)
                    .frame(width:max(1,min(work.width-12,440)))
                    .position(x:work.midX,y:work.maxY-(session.error.isEmpty ? 46:84))
                    .accessibilityAction(.escape) { session.pause() }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .animation(reduced ? nil:.easeOut(duration:0.17),value:session.running)
        .onChange(of:work,initial:true) { old,new in
            if old != new && !session.question.isEmpty { session.pause() }
            session.work = new
        }
        .onChange(of:blocked) { _,value in if value { session.pause() } }
        .task(id:blocked) {
            guard !blocked, !Task.isCancelled else { return }
            session.canvasReady()
        }
        .sheet(isPresented:$details) { detailPanel }
    }

    private var detailPanel: some View {
        @Bindable var model = session
        return NavigationStack {
            List {
                if !ended {
                    Picker(selection:$model.rate) {
                        Text("慢速",tableName:"Assistant").tag(0.62)
                        Text("正常",tableName:"Assistant").tag(1.0)
                        Text("快速",tableName:"Assistant").tag(3.0)
                    } label: { Text("书写速度",tableName:"Assistant") }.pickerStyle(.segmented)
                    if session.canShorten {
                        Toggle(isOn:$model.brief) { Text("后面只写答案",tableName:"Assistant") }
                    }
                    Button { details = false; session.run() } label: { Text("继续书写",tableName:"Assistant") }
                        .accessibilityIdentifier("tutor-write-resume")
                    if session.canSkip {
                        Button { details = false; session.skip() } label: { Text("跳过此题",tableName:"Assistant") }
                    }
                    if session.hasNextPage {
                        Button { details = false; session.skipPage() } label: { Text("跳过此页",tableName:"Assistant") }
                    }
                }
                Button { details = false; session.locate() } label: { Text("回到开始位置",tableName:"Assistant") }
                Button(role:.destructive) {
                    details = false
                    session.retract(all:true)
                } label: { Text("撤回本次书写",tableName:"Assistant") }
                    .accessibilityIdentifier("tutor-write-retract-all")
                    .disabled(session.count == 0)
                if !session.written.isEmpty {
                    Section {
                        ForEach(session.written) { record in
                            Button { details = false; session.reveal(record) } label: {
                                Label { Text(verbatim:record.label) } icon: { Image(systemName:"scope") }
                            }
                        }
                    } header: { Text("已写入的题目",tableName:"Assistant") }
                }
                if !session.issues.isEmpty {
                    Section {
                        ForEach(session.issues) { issue in
                            Button { details = false; session.locate(issue.target) } label: {
                                VStack(alignment:.leading) {
                                    Text(verbatim:issue.label).bold()
                                    Text(verbatim:issue.detail).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: { Text("待核对",tableName:"Assistant") }
                }
            }.navigationTitle(Text("现场书写",tableName:"Assistant"))
             .toolbar { Button("完成") { details = false } }
        }.presentationDetents([.medium,.large])
    }
}
