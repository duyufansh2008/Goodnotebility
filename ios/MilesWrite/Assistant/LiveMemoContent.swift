import SwiftUI

/// Keep the original fallback for copying, exports and old readers. Remove a
/// generated suffix for display only when it exactly matches the typed data.
struct LiveMemoDocument {
    let body: String
    let equation: String
    let rows: [[String]]

    init(_ item: BoardBlock) {
        let graph = item.liveMemo?.equation ?? ""
        let table = item.liveMemo?.table ?? []
        let suffix = ([graph] + table.map { $0.joined(separator:" · ") }).filter { !$0.isEmpty }.joined(separator:"\n")
        let hasSuffix = !suffix.isEmpty && (item.text == suffix || item.text.hasSuffix("\n"+suffix))
        body = hasSuffix ? String(item.text.dropLast(suffix.count)).tutorTrim : item.text
        equation = hasSuffix ? graph : ""
        rows = hasSuffix ? table : []
    }

    init(_ memo: LiveSession.Memo) {
        body = memo.text
        equation = memo.equation
        rows = memo.table ?? []
    }
}

struct LiveMemoPaper: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.primary).padding(.horizontal,16).padding(.vertical,10)
            .background {
                RoundedRectangle(cornerRadius:19).fill(Color(uiColor:.systemBackground))
                    .overlay(RoundedRectangle(cornerRadius:19).fill(Color.yellow.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius:19).strokeBorder(.primary.opacity(0.09)))
            }.shadow(color:.black.opacity(0.14),radius:14,y:4)
    }
}

struct LiveMemoContent: View {
    let content: LiveMemoDocument
    let plot: BoardBlock?
    var board:CanvasController? = nil
    var memoID:String? = nil
    @State private var working:Int?
    @State private var tracing = false
    @State private var unverified = false
    @ScaledMetric(relativeTo:.body) private var size: CGFloat = 17
    private var figure: BoardBlock? {
        if let plot, plot.kind != .sheet { return plot }
        guard !content.equation.isEmpty else { return nil }
        return LiveStep(say:"",equation:content.equation).figure()
    }
    private func resized(_ block: BoardBlock, to size: CGSize) -> BoardBlock {
        var copy = block
        copy.frame = CGRect(origin:.zero,size:size)
        return copy
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if !content.body.isEmpty {
                TutorRichText(source:content.body,size:size,live:false)
                if let proof = LiveCalculation.check(content.body) { LiveWorking(value:proof) }
            }
            if !content.equation.isEmpty {
                TutorRichText(source:"$"+content.equation+"$",size:size)
            }
            if let figure {
                GeometryReader { proxy in
                    let copy = resized(figure,to:proxy.size)
                    BlockLayer(item:copy,selected:false)
                }.aspectRatio(1.6,contentMode:.fit)
            }
            if !content.rows.isEmpty {
                ScrollView(.horizontal) {
                    Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:8) {
                        ForEach(content.rows.indices,id:\.self) { row in
                            let cells = content.rows[row]
                            let title = cells.first?.lowercased() ?? ""
                            let total = ["total","profit","net ","合计","合計","利润","利潤","合共"].contains(where:title.hasPrefix)
                            if total { Divider().gridCellUnsizedAxes(.horizontal) }
                            GridRow {
                                ForEach(cells.indices,id:\.self) { column in
                                    Group {
                                        if column == cells.count-1, LiveCalculation.row(content.rows,at:row) != nil {
                                            Button { working = working == row ? nil : row; unverified = false; tracing = false } label: {
                                                Text(verbatim:cells[column]).underline().foregroundStyle(Color.accentColor)
                                                    .frame(minHeight:44)
                                            }.accessibilityHint(Text("查看计算过程",tableName:"Assistant"))
                                        } else { Text(verbatim:cells[column]) }
                                    }
                                        .font(row == 0 || total ? .subheadline.weight(.semibold) : .subheadline)
                                        .monospacedDigit()
                                        .foregroundStyle(row == 0 ? Color.secondary : Color.primary)
                                        .frame(maxWidth:column == 0 ? 186 : 156,alignment:column == 0 ? .leading : .trailing)
                                        .multilineTextAlignment(column == 0 ? .leading : .trailing)
                                }
                            }.accessibilityElement(children:.combine)
                            if working == row, let proof = LiveCalculation.row(content.rows,at:row) {
                                VStack(alignment:.leading) {
                                    LiveWorking(value:proof)
                                    if board != nil && memoID != nil {
                                        Button(String(localized:"在原题中定位",table:"Assistant")) { tracing = true }
                                            .disabled(tracing).frame(minHeight:44)
                                        if unverified { Text("无法确认原文位置",tableName:"Assistant").font(.footnote) }
                                    }
                                }.task(id:tracing) {
                                    if tracing { await highlight(proof) }
                                }
                            }
                            if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                        }
                    }.padding(.vertical,6)
                }.scrollBounceBehavior(.basedOnSize,axes:.horizontal)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
    }

    private func highlight(_ proof:LiveCalculation) async {
        guard let board, let memoID, board.ready, !proof.inputs.isEmpty else { tracing = false; return }
        let revision = board.contentRevision
        var viewport = board.visible
        let players = proof.inputs.map { _ in TutorWritingPlayback() }
        defer {
            for player in players { player.clear() }
            if !Task.isCancelled { tracing = false }
        }
        unverified = true
        func valid() -> Bool {
            !Task.isCancelled && UIApplication.shared.applicationState == .active && board.acceptsTutorWriting &&
            board.contentRevision == revision && board.visible == viewport &&
            board.blocks.contains { $0.id == memoID && LiveMemoDocument($0).rows == content.rows }
        }
        let reading = LiveReading.plan(view:viewport,pages:board.pages,current:board.currentPage,
                                       blocks:board.blocks,selected:board.selected,screenOnly:false)
        guard valid(), reading.expanded, board.blocks.contains(where:{ $0.id == memoID && reading.area.contains($0.frame) }),
              let image = try? reading.image(on:board), let bitmap = image.cgImage else { return }
        let index = LivePageIndex()
        do {
            try await index.load(bitmap)
            let boxes = await index.sources(proof.inputs)
            guard valid(), boxes.count == players.count else { return }
            let frames = boxes.map { reading.detail($0,label:"").area }
            let bounds = frames.reduce(CGRect.null) { $0.union($1) }
            if !viewport.contains(bounds) {
                board.go(to:CGPoint(x:bounds.midX,y:bounds.midY),animated:false)
                viewport = board.visible
            }
            guard valid(), frames.allSatisfy({ viewport.intersects($0) }) else { return }
            unverified = false
            for (player,frame) in zip(players,frames) { player.point(at:frame,on:board) }
            for _ in 0..<40 {
                try await Task.sleep(for:.milliseconds(50))
                if !valid() { break }
            }
        } catch {}
    }
}
