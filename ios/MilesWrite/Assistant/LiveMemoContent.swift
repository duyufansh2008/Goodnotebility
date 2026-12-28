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
                                    Text(verbatim:cells[column])
                                        .font(row == 0 || total ? .subheadline.weight(.semibold) : .subheadline)
                                        .monospacedDigit()
                                        .foregroundStyle(row == 0 ? Color.secondary : Color.primary)
                                        .frame(maxWidth:column == 0 ? 186 : 156,alignment:column == 0 ? .leading : .trailing)
                                        .multilineTextAlignment(column == 0 ? .leading : .trailing)
                                }
                            }.accessibilityElement(children:.combine)
                            if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                        }
                    }.padding(.vertical,6)
                }.scrollBounceBehavior(.basedOnSize,axes:.horizontal)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
    }
}
