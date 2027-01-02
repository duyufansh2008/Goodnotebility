import SwiftUI

/// Only this subtree observes the recent audio envelope.
struct LiveOrb: View {
    let phase: LivePhase
    let level: Double
    var samples: [Double] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let sounding = phase == .listening || phase == .speaking
        let energy = reduced || !sounding ? 0 : level
        let tint = phase == .speaking ? Color.indigo : Color.blue
        ZStack {
            Circle().fill(tint.opacity(0.15 + energy*0.18)).blur(radius:5)
                .scaleEffect(1 + energy*0.22)
            Circle().fill(LinearGradient(colors:phase == .paused ? [.gray,.secondary] : [.cyan,tint,.indigo],
                                         startPoint:.topLeading,endPoint:.bottomTrailing))
            if sounding && !reduced && !samples.isEmpty {
                HStack(spacing:1.6) {
                    ForEach(0..<7,id:\.self) { i in
                        let j = samples.count - 7 + i
                        let amplitude = j < 0 ? 0 : samples[j]
                        Capsule().frame(width:2.3,height:3 + 17*amplitude)
                    }
                }
            } else if phase == .working || phase == .preparing {
                ProgressView().controlSize(.small).tint(.white)
            } else {
                Image(systemName:phase == .paused ? "pause.fill" : phase == .speaking ? "speaker.wave.2.fill" : "mic.fill")
                    .font(.footnote.weight(.semibold))
            }
        }.foregroundStyle(.white)
            .animation(reduced ? nil : .easeOut(duration:0.085),value:samples)
            .accessibilityHidden(true)
    }
}

struct LiveLaunch: View {
    var start: (CGPoint,Bool) -> Void
    var mic = false
    var dictate: (() -> Void)?
    var body: some View {
        GeometryReader { proxy in
            let rect = proxy.frame(in:.global)
            let point = CGPoint(x:rect.midX,y:rect.midY)
            Button { start(point,false) } label: {
                Image(systemName:mic ? "mic.fill":"waveform")
                    .font(.system(size:18,weight:.semibold)).frame(width:44,height:44)
                    .foregroundStyle(mic ? Color.primary : Color(uiColor:.systemBackground))
                    .background(mic ? Color.clear : Color.primary,in:Circle())
                    .shadow(color:.black.opacity(mic ? 0 : 0.14),radius:6,y:3)
            }.buttonStyle(LivePressStyle()).accessibilityLabel(Text(verbatim:"Live"))
                .accessibilityIdentifier(mic ? "chat-live" : "global-live")
                .contextMenu {
                    Button { start(point,true) } label: { Label(String(localized:"键盘输入",table:"Assistant"),systemImage:"keyboard") }.accessibilityIdentifier("live-keyboard")
                    if let dictate { Button(action:dictate) { Label(String(localized:"本机语音输入",table:"Assistant"),systemImage:"mic") } }
                }
        }.frame(width:44,height:44)
    }
}

struct LiveSurface: View {
    let board:CanvasController
    @Bindable var session: LiveSession
    let approve: () -> Void
    let apply: (Bool) -> Void
    let erase: () -> Void
    let pin: (LiveSession.Memo) -> Void
    let ownsCaption: @MainActor (TutorCanvasShortcutScope) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var landed = false
    @State private var raised = false
    @AppStorage(LiveNarration.key) private var language = LiveNarration.automatic
    @FocusState private var typing: Bool

    var body: some View {
        let captionPresentationID = session.captionReader?.id
        GeometryReader { geo in
            let frame = geo.frame(in:.global)
            let center = CGPoint(x:geo.size.width/2,y:geo.size.height/2)
            let point = session.origin.map { CGPoint(x:$0.x-frame.minX,y:$0.y-frame.minY) } ?? center
            let compact = raised || session.keyboard || geo.size.height < 400
            let sideTitle = min(294,max(110,geo.size.width-155))
            let brief = session.caption.isEmpty && session.transcript.isEmpty && !session.monitoring && session.readingLabel == nil
            let x = compact || brief || geo.size.width < 640 ? center.x : center.x+(sideTitle+10)/2
            let y = compact ? max(42,geo.size.height-(session.keyboard ? 198:139)) : center.y
            ZStack {
                if session.choosingBook {
                    LiveBookPicker(session:session)
                        .frame(maxWidth:440, maxHeight:min(240,geo.size.height * 0.42))
                        .padding(.horizontal,12).frame(maxHeight:.infinity, alignment:.top).padding(.top,8)
                }
                if session.memoOpen && !session.memos.isEmpty && !session.choosingBook {
                    LiveMemoPad(board:board,session:session,pin:pin)
                        .frame(width:max(0,min(362,geo.size.width-28)),height:min(440,max(145,geo.size.height-230)))
                        .position(x:max(center.x,geo.size.width-204),y:max(90,(geo.size.height-185)/2))
                        .transition(.asymmetric(insertion:.scale(scale:0.45,anchor:.bottomTrailing).combined(with:.opacity),
                                                removal:.scale(scale:0.82).combined(with:.opacity)))
                }
                if landed {
                    VStack(spacing:9) {
                        if !session.proposals.isEmpty { categories }
                        else if let name = session.permission {
                            ViewThatFits(in:.vertical) {
                                permissionCard(name).fixedSize(horizontal:false,vertical:true)
                                ScrollView { permissionCard(name) }
                            }
                            .frame(maxHeight:geo.size.height * 0.64,alignment:.bottom)
                        } else if session.keyboard {
                            HStack {
                                TextField(String(localized:"输入问题",table:"Assistant"),text:$session.draft,axis:.vertical).lineLimit(1...3)
                                    .focused($typing).submitLabel(.send).onSubmit(send).accessibilityIdentifier("live-input")
                                Button(action:send) { Image(systemName:"arrow.up.circle.fill").font(.title2).frame(width:44,height:44) }
                                    .disabled(session.draft.tutorTrim.isEmpty).accessibilityIdentifier("live-send")
                            }.padding(.leading,16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24))
                        }
                        if session.proposals.isEmpty && session.permission == nil && !session.keyboard {
                            LiveClassroomBar(session:session)
                        }
                        controls
                    }
                    .frame(maxWidth:460).padding(.horizontal,12)
                    .frame(maxHeight:.infinity,alignment:.bottom).padding(.bottom,10)
                    .transition(.move(edge:.bottom).combined(with:.opacity))
                }
                HStack(spacing:10) {
                    Button(action:session.microphone) {
                        LivePulse(session:session)
                            .frame(width:compact ? 38 : 54,height:compact ? 38 : 54).frame(minWidth:44,minHeight:44)
                    }.buttonStyle(LivePressStyle()).accessibilityIdentifier("live-orb")
                        .disabled(session.phase.press == .wait)
                        .accessibilityLabel(Text(verbatim: session.phase.buttonLabel))
                    if landed {
                        LiveCaptions(session:session, ownsCaption: ownsCaption).frame(width:brief ? nil : sideTitle,alignment:.leading)
                            .transition(.opacity.combined(with:.scale(scale:0.92,anchor:.leading)))
                    }
                }.padding(landed ? 9:0)
                    .background { if landed { RoundedRectangle(cornerRadius:30).fill(.regularMaterial) } }
                    .opacity((session.keyboard && session.caption.isEmpty) || !session.proposals.isEmpty || session.permission != nil ? 0 : 1)
                    .allowsHitTesting(session.proposals.isEmpty && session.permission == nil && !(session.keyboard && session.caption.isEmpty))
                    .position(landed ? CGPoint(x:x,y:y) : point)
            }
            .animation(reduced ? nil:.smooth(duration:0.25),value:session.permission)
            .animation(reduced ? nil:.smooth(duration:0.25),value:session.phase)
            .animation(reduced ? nil:.smooth(duration:0.39),value:compact)
            .animation(reduced ? nil:.spring(duration:0.38,bounce:0.14),value:session.memoOpen)
        }
        .animation(reduced ? nil:.smooth(duration:0.22),value:session.keyboard)
        .task {
            if !reduced && !session.keyboard {
                do { try await Task.sleep(for:.milliseconds(18)) } catch { return }
            }
            withAnimation(reduced ? nil:.spring(duration:0.51,bounce:0.12)) { landed = true }
            typing = session.keyboard
            if !reduced { try? await Task.sleep(for:.milliseconds(1350)) }
            raised = true
        }
        .sheet(isPresented:$session.showingHistory,onDismiss:{
            let resume = session.resumeAfterHistory
            session.resumeAfterHistory = false
            if resume && session.phase == .paused && session.turn == nil { session.resumeSoon() }
        }) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:18) {
                        ForEach(Array(session.history.enumerated()),id:\.offset) { _,text in
                            HStack(alignment:.top) {
                                Text(verbatim:text).textSelection(.enabled)
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                Button {
                                    session.resumeAfterHistory = false
                                    session.showingHistory = false
                                    session.spoken = true
                                    session.narrate(text)
                                    session.resumeSoon()
                                } label: { Image(systemName:"speaker.wave.2").frame(width:44,height:44) }
                                    .accessibilityLabel(Text("重听这一步",tableName:"Assistant"))
                            }
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.padding()
                }.defaultScrollAnchor(.bottom)
                    .navigationTitle(Text("Live 字幕",tableName:"Assistant"))
                    .toolbar { Button("完成") { session.showingHistory = false } }
            }.presentationDetents([.medium,.large])
        }
        // Reading the current segment is not replaying history. In particular,
        // it never calls interrupt(), narrate(), resumeSoon(), or the mic.
        .sheet(item: Binding<LiveCaptionReading?>(get: {
            // Keep the actual presentation's identity even during dismissal.
            // An old native nil callback must never clear a later reader.
            session.presentedCaptionReader(id: captionPresentationID)
        }, set: { item in
            if item == nil { session.dismissPresentedCaptionReader(id: captionPresentationID) }
        })) { offered in
            NavigationStack {
                if let words = session.visibleCaption(in: offered, ownedBy: ownsCaption) {
                    LiveCaptionReadingContent(words: words, phaseLabel: session.displayedPhase.label,
                                              monitoring: session.monitoring)
                        .navigationTitle(Text("本段字幕", tableName: "Assistant"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { session.closeCaptionReader(id: offered.id) }
                                    .accessibilityIdentifier("live-caption-done")
                            }
                        }
                }
            }.presentationDetents([.large])
        }
        .onChange(of:session.canDisplayCaptionReader && (session.scope.map { ownsCaption($0) } ?? false)) { _, allowed in
            if !allowed { session.closeCaptionReader() }
        }
        .onChange(of:language) { _,_ in session.voiceOverride = nil }
        .onChange(of:session.keyboard) { _, shown in typing = shown }
    }

    private func send() { if !session.draft.tutorTrim.isEmpty { session.submit(session.draft) } }

    private var categories: some View {
        VStack(spacing:10) {
            ScrollView {
                ForEach(session.proposals) { item in
                    HStack { Text(verbatim:item.book.name).lineLimit(1); Spacer(); Text(verbatim:item.label).foregroundStyle(.secondary) }
                }
            }.frame(maxHeight:182)
            HStack {
                Button(String(localized:"取消",table:"Assistant")) { session.proposals = []; session.resumeSoon() }
                Spacer()
                Button(String(localized:"确认分类",table:"Assistant")) { apply(false) }.buttonStyle(.borderedProminent)
            }
        }.font(.callout).padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:23))
    }

    private func permissionCard(_ name:String) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:10) {
                Image(systemName:"lock.shield.fill").foregroundStyle(Color.accentColor).font(.title2)
                Text("允许发送给外部 AI？",tableName:"Assistant").font(.headline)
                Spacer(minLength:0)
                Button(role:.cancel) {
                    session.interrupt()
                    session.pendingKey = nil
                    session.retry = nil
                } label: {
                    Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel(Text("取消",tableName:"Assistant"))
            }
            let details = name.split(separator:"\n",maxSplits:1)
            VStack(alignment:.leading,spacing:6) {
                if let provider = details.first {
                    Text(verbatim:String(provider)).font(.subheadline.weight(.semibold))
                }
                if details.count == 2 {
                    Text(verbatim:String(details[1])).font(.subheadline).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal:false,vertical:true)
            ViewThatFits(in:.horizontal) {
                HStack { permissionActions.fixedSize(horizontal:true,vertical:false) }
                VStack { permissionActions }
            }.frame(maxWidth:.infinity,alignment:.trailing)
        }.padding(18)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:24).stroke(.primary.opacity(0.09)) }
            .shadow(color:.black.opacity(0.09),radius:14,y:5)
    }

    @ViewBuilder private var permissionActions: some View {
        if session.pendingExpansion {
            Button {
                guard let retry = session.retry else { return }
                session.screenOnly = true
                session.pendingKey = nil
                session.accessKey = nil
                session.submit(retry)
            } label: {
                Text("仅当前画面",tableName:"Assistant").frame(maxWidth:.infinity,minHeight:34)
            }.buttonStyle(.bordered)
        }
        Button(action:approve) {
            Text("允许本轮 Live",tableName:"Assistant").fontWeight(.semibold).frame(maxWidth:.infinity,minHeight:34)
        }.buttonStyle(.borderedProminent).accessibilityIdentifier("live-approve")
    }

    private var controls: some View {
        let reading = LiveControlPresentation.readAloud(enabled: session.spoken)
        let input = LiveControlPresentation.input(keyboardShown: session.keyboard)
        return HStack(spacing:0) {
            action(reading.icon, reading.action) {
                session.spoken.toggle()
                UserDefaults.standard.set(session.spoken,forKey:"live.spoken")
                if !session.spoken {
                    session.stopMonitoring()
                    session.speech.stop()
                    if session.phase == .speaking { session.phase = .answering }
                }
                else if !session.paused && !session.caption.isEmpty && session.phase == .answering { session.narrate(session.caption) }
            }
            .accessibilityValue(Text(LocalizedStringKey(reading.state),tableName:"Assistant"))
            .accessibilityIdentifier(reading.identifier)
            action(input.icon, input.action) {
                if session.keyboard { session.microphone() }
                else { session.interrupt(); session.proposals = []; session.keyboard = true; session.wantsVoice = false }
            }
            .accessibilityValue(Text(LocalizedStringKey(input.state),tableName:"Assistant"))
            .accessibilityIdentifier(input.identifier)
            .disabled(session.phase == .finalizing)
            if session.paused || session.turn != nil || session.phase == .speaking {
                action(session.paused ? "play.fill":"pause.fill",session.paused ? "继续":"暂停") {
                    session.paused.toggle()
                    session.speech.pauseLive(session.paused)
                }.accessibilityIdentifier("live-pause")
                #if DEBUG && targetEnvironment(simulator)
                .accessibilityValue(Text(verbatim: session.speech.heldTurn.map { id in
                    "\(id.uuidString):\(session.speech.stopCount):\(session.speech.current == id ? "held" : "stopped")"
                } ?? ""))
                #endif
            }
            if !session.memos.isEmpty { action("note.text","便签") { session.memoOpen.toggle() }.accessibilityIdentifier("live-memos") }
            Menu {
                LiveNarrationPicker().pickerStyle(.menu)
                LiveListeningPicker().pickerStyle(.menu)
                Toggle(String(localized:"耳机讲解时开麦听「等一下」",table:"Assistant"),isOn:$session.handsFree)
                Toggle(String(localized:"联网",table:"Assistant"),isOn:Binding(get:{session.online},set:{ value in
                    session.online = value
                    UserDefaults.standard.set(value,forKey:"live.online")
                    if !value { session.interrupt() }
                }))
                if session.screenOnly {
                    Button(String(localized:"自动查看整页",table:"Assistant")) {
                        session.screenOnly = false
                        session.accessKey = nil
                    }.disabled(session.turn != nil || session.permission != nil)
                }
                if !session.history.isEmpty {
                    Button(String(localized:"查看字幕",table:"Assistant")) {
                        let listening = session.phase == .listening && session.input.listening
                        if session.input.active { session.interrupt() }
                        session.resumeAfterHistory = listening
                        session.showingHistory = true
                    }.disabled(session.phase == .finalizing || session.turn != nil || session.phase == .speaking)
                }
                if !session.batches.isEmpty {
                    Button(String(localized:"撤回上一步",table:"Assistant")) { session.submit("撤回上一步") }
                    Button(String(localized:"撤回本题",table:"Assistant")) { session.submit("撤回本题") }
                }
                if session.readingLabel != nil && session.permission == nil {
                    Button(String(localized:"给我一点提示",table:"Assistant")) { session.submit(String(localized:"给我一点提示",table:"Assistant")) }
                    Button(String(localized:"完整解答",table:"Assistant")) { session.submit(String(localized:"完整解答",table:"Assistant")) }
                    Button(String(localized:"我来算",table:"Assistant")) { session.leaveForPractice() }
                }
                if !session.applied.isEmpty { Button(String(localized:"撤回分类",table:"Assistant")) { apply(true) } }
                if let query = session.retry { Button(String(localized:"重试",table:"Assistant")) { session.submit(query) } }
                Button(session.phase.buttonLabel, action:session.microphone)
                    .disabled(session.phase.press == .wait || session.permission != nil || !session.proposals.isEmpty)
            } label: { Image(systemName:"ellipsis").frame(width:44,height:44) }
            if session.hasWriting {
                action("eraser","撤回本次书写",erase).accessibilityIdentifier("live-erase")
            }
            action("xmark","结束") {
                if session.unprotectedMemos.isEmpty { session.end() }
                else { session.interrupt(); session.closeWarning = true }
            }.accessibilityIdentifier("live-close")
                .confirmationDialog(String(localized:"便签尚未保存",table:"Assistant"),isPresented:$session.closeWarning,
                                    titleVisibility:.visible) {
                    Button(String(localized:"复制并结束",table:"Assistant")) {
                        let text = session.unprotectedMemos.map {
                            ([$0.text,$0.equation] + ($0.table ?? []).map { $0.joined(separator:" · ") }).joined(separator:"\n")
                        }.joined(separator:"\n\n")
                        UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                        session.end()
                    }
                    Button(String(localized:"留在这里",table:"Assistant"),role:.cancel) { session.memoOpen = true }
                }
        }.font(.system(size:17,weight:.medium))
            .animation(reduced ? nil:.smooth(duration:0.24),value:session.hasWriting)
            .animation(reduced ? nil:.smooth(duration:0.24),value:session.memos.isEmpty).buttonStyle(LivePressStyle())
            .padding(3).background(.thickMaterial,in:Capsule()).shadow(color:.black.opacity(0.1),radius:10,y:3)
    }

    private func action(_ icon:String,_ title:String,_ run:@escaping () -> Void) -> some View {
        Button(action:run) { Image(systemName:icon).frame(width:44,height:44).contentShape(Circle()) }
            .accessibilityLabel(Text(LocalizedStringKey(title),tableName:"Assistant"))
    }
}

private struct LivePulse: View {
    let session: LiveSession
    var body: some View {
        LiveOrb(phase:session.displayedPhase,level:session.level,samples:session.samples)
    }
}

private struct LiveCaptions: View {
    let session: LiveSession
    let ownsCaption: @MainActor (TutorCanvasShortcutScope) -> Bool
    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            Text(verbatim:session.phase == .listening && session.settling
                 ? String(localized:"说完了？继续说或点按发送",table:"Assistant") : session.displayedPhase.label)
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if session.monitoring {
                Label(String(localized:"麦克风开启 · 说「等一下」可打断",table:"Assistant"),systemImage:"mic.fill")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if session.systemVoice && session.phase == .speaking {
                Text("本次使用系统声音",tableName:"Assistant").font(.caption2).foregroundStyle(.secondary)
            }
            if let label = session.readingLabel {
                Text(verbatim:label).font(.caption2).lineLimit(2).foregroundStyle(.secondary)
            }
            let words = session.transcript.isEmpty ? session.caption : session.transcript
            if !words.isEmpty {
                HStack(spacing: 4) {
                    ScrollView {
                        TutorRichText(source: LiveCaptionReading.preview(words), size:16,live:true)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.defaultScrollAnchor(.bottom).frame(height:words.count < 15 ? 23 : 57)
                    if session.canOfferFullCaption, let scope = session.scope, ownsCaption(scope) {
                        Button {
                            session.openCaptionReader(in: scope, words: words, ownedBy: ownsCaption)
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                Text("全文", tableName: "Assistant").fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                            }.font(.caption.weight(.semibold))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(Text("展开本段字幕", tableName: "Assistant"))
                            .accessibilityIdentifier("live-expand-caption")
                    }
                }
            }
        }.accessibilityElement(children:.contain).accessibilityIdentifier("live-caption")
    }
}

extension LivePhase {
    var buttonLabel: String {
        switch press {
        case .wait: return label
        case .finish: return String(localized:"说完了",table:"Assistant")
        case .speak: return self == .paused || self == .idle
            ? String(localized:"开始说话",table:"Assistant") : String(localized:"打断并说话",table:"Assistant")
        }
    }

    var label: String {
        switch self {
        case .idle: return "Live"
        case .preparing: return String(localized:"正在准备麦克风",table:"Assistant")
        case .finalizing: return String(localized:"正在整理这句话",table:"Assistant")
        case .answering: return String(localized:"正在回答",table:"Assistant")
        case .writing: return String(localized:"正在写入笔记",table:"Assistant")
        case .listening: return String(localized:"正在听 · 说完可点按发送",table:"Assistant")
        case .working: return String(localized:"思考中",table:"Assistant")
        case .speaking: return String(localized:"讲解中",table:"Assistant")
        case .paused: return String(localized:"已暂停",table:"Assistant")
        }
    }
}

private struct LiveMemoPad: View {
    let board:CanvasController
    @Bindable var session: LiveSession
    let pin: (LiveSession.Memo) -> Void
    var body: some View {
        let current = session.currentMemo
        let uncertain = current.map { session.uncertainRecoveredMemoIDs.contains($0.id) } ?? false
        VStack {
            HStack {
                Image(systemName:"note.text")
                Menu(String(localized:"便签",table:"Assistant")) {
                    ForEach(session.memos) { memo in
                        Button { session.selectedMemo = memo.id } label: { Text(verbatim:String(memo.text.prefix(22))) }
                    }
                }
                Spacer()
                Button(current?.saved == true ? String(localized:"复制到新页",table:"Assistant")
                       : String(localized:"写入新页",table:"Assistant")) { if let current { pin(current) } }
                    .disabled(uncertain).accessibilityIdentifier("live-pin")
                Button { session.memoOpen = false } label: { Image(systemName:"xmark").frame(width:40,height:40) }
            }.font(.subheadline.bold())
            Divider()
            if let current {
                Text(verbatim:current.saved ? String(localized:"已留在纸上，点便签可展开",table:"Assistant")
                    : current.draftPage != nil ? String(localized:"草稿已保存在本机，重开本页可找回",table:"Assistant")
                    : uncertain ? String(localized:"便签可能已有部分内容写入。请先核对笔记，结束时可选择复制并结束。",table:"Assistant")
                    : String(localized:"便签仅暂存在内存。请保存，或在结束时选择复制并结束；锁屏或强退后可能无法找回。",table:"Assistant"))
                    .font(.caption).foregroundStyle(current.saved || current.draftPage != nil ? Color.secondary : Color.orange)
                if !current.saved {
                    HStack {
                        Button(String(localized:"重试保存",table:"Assistant")) {
                            session.pinDraft = current.id
                        }.disabled(session.turn != nil || uncertain)
                        Spacer()
                        Button(String(localized:"删除草稿",table:"Assistant"),role:.destructive) {
                            session.discardDraft = current.id
                        }.disabled(session.turn != nil)
                    }.font(.subheadline)
                }
                ScrollView {
                    LiveMemoContent(content:.init(current),plot:current.plot,board:board,memoID:current.saved ? current.id.uuidString : nil).id(current.id)
                }
            }
        }.modifier(LiveMemoPaper())
            .confirmationDialog(String(localized:"删除这张本机草稿？",table:"Assistant"),
                isPresented:Binding(get:{ session.discardDraft != nil },set:{ if !$0 { session.discardDraft = nil } }),
                titleVisibility:.visible,presenting:session.discardDraft) { id in
                Button(String(localized:"删除草稿",table:"Assistant"),role:.destructive) {
                    guard let memo = session.memos.first(where:{ $0.id == id }), !memo.saved else { return }
                    do { try session.discard(memo) }
                    catch { session.caption = error.localizedDescription }
                }
            }
    }
}

private struct LiveBookPicker: View {
    let session: LiveSession

    var body: some View {
        let group = session.bookChoiceGroup
        ScrollView {
            VStack(alignment:.leading,spacing:2) {
                ForEach(Array(group.visible.enumerated()), id:\.element.id) { index, choice in
                    Button {
                        session.submitBookChoice(position: index, expectedID: choice.id, groupIndex: group.index)
                    } label: {
                        HStack {
                            Image(systemName:"\(index+1).circle")
                            Text(verbatim:choice.label).multilineTextAlignment(.leading)
                        }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                    }.accessibilityIdentifier("live-choice-\(index+1)")
                }
                if group.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            cancel
                            Spacer(minLength: 8)
                            navigation(group, compact: false)
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) {
                            cancel
                            navigation(group, compact: true)
                        }
                    }
                } else {
                    HStack {
                        cancel
                        Spacer()
                    }
                }
            }.padding(.horizontal,14)
        }.scrollBounceBehavior(.basedOnSize)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
            .disabled(session.turn != nil || session.phase == .finalizing)
    }

    private var cancel: some View {
        Button { session.submit("取消") } label: {
            Text("取消").frame(minWidth:44,minHeight:44).contentShape(Rectangle())
        }.accessibilityIdentifier("live-choice-cancel")
    }

    private func navigation(_ group: LiveBookGroup, compact: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                session.submitBookGroup(.previous, from: group)
            } label: {
                Group {
                    if compact { Image(systemName:"chevron.backward") }
                    else { Text("上一组",tableName:"Assistant") }
                }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            }
                .accessibilityLabel(Text("上一组",tableName:"Assistant"))
                .accessibilityIdentifier("live-choice-previous-group")
                .disabled(group.destination(.previous) == nil)
            Text(verbatim:"\(group.index+1)/\(group.count)").font(.caption.monospacedDigit())
                .accessibilityLabel(Text("第 \(group.index+1) / \(group.count) 组",tableName:"Assistant"))
                .accessibilityIdentifier("live-choice-group")
            Button {
                session.submitBookGroup(.next, from: group)
            } label: {
                Group {
                    if compact { Image(systemName:"chevron.forward") }
                    else { Text("下一组",tableName:"Assistant") }
                }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            }
                .accessibilityLabel(Text("下一组",tableName:"Assistant"))
                .accessibilityIdentifier("live-choice-next-group")
                .disabled(group.destination(.next) == nil)
        }
    }
}

private struct LiveClassroomBar: View {
    let session: LiveSession
    var body: some View {
        HStack(spacing:10) {
            if let words = session.pickRegion {
                Button(String(localized:"讲当前画面",table:"Assistant")) {
                    session.screenOnly = true
                    session.accessKey = nil
                    session.submit(words)
                }
            } else if session.practice {
                Button(String(localized:"检查这一步",table:"Assistant")) {
                    session.submit(String(localized:"检查这一步",table:"Assistant"))
                }.buttonStyle(.borderedProminent)
                Button(String(localized:"给我一点提示",table:"Assistant")) {
                    session.submit(String(localized:"给我一点提示",table:"Assistant"))
                }
            } else if let words = session.continuationQuestion, session.turn == nil {
                Button(String(localized:"补看下一页",table:"Assistant")) {
                    session.includeNext = true
                    session.accessKey = nil
                    session.submit(words)
                }
            }
            if session.canContinue && !session.practice && session.pickRegion == nil {
                Button(String(localized:"接着讲",table:"Assistant")) { session.submit("继续") }
            }
        }.font(.subheadline.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
}
