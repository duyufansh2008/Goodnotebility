import SwiftUI
import UniformTypeIdentifiers

/// Observe streaming text in the pending row, independent of the completed
/// answers, attachment picker and send plan.
struct TutorReplyFeedback: View {
    let request: TutorRequestState
    let copiedTurn: UUID?
    let canCopy: @MainActor (TutorInput) -> Bool
    let canRetry: @MainActor (TutorInput) -> Bool
    let copied: @MainActor (UUID) -> Void
    let resend: @MainActor (TutorInput) -> Void
    let discarded: @MainActor () -> Void

    var body: some View {
        if let outgoing = request.pending ?? request.retry {
            VStack(alignment: .trailing, spacing: 6) {
                Text(verbatim: outgoing.question).textSelection(.enabled)
                    .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("chat-outgoing")
                if !outgoing.pages.isEmpty || outgoing.pdfQuestion != nil {
                    Label(outgoing.name, systemImage: "paperclip").font(.caption).foregroundStyle(.secondary)
                }
                if request.retry != nil && !request.isRunning {
                    HStack {
                        Button("放弃") { request.restoreRetry(nil); discarded() }
                        if canCopy(outgoing) {
                            Button(LocalizedStringKey(copiedTurn == outgoing.id ? "已复制问题" : "复制问题"),
                                   systemImage: "doc.on.doc") {
                                guard canCopy(outgoing) else { return }
                                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: outgoing.text]],
                                                              options: [.localOnly: true])
                                copied(outgoing.id)
                            }
                        }
                        if canRetry(outgoing) {
                            Button("重试", systemImage: "arrow.clockwise") {
                                guard canRetry(outgoing) else { return }
                                resend(outgoing)
                            }.accessibilityIdentifier("chat-retry")
                        } else {
                            Text("原页已失效。可复制问题后重新选页。", tableName: "TutorSinglePDF").font(.caption)
                        }
                    }.buttonStyle(.bordered).controlSize(.small)
                }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        if !request.interrupted.isEmpty, let retry = request.retry, retry.pdfQuestion == nil {
            GroupBox("未完成的回答") {
                TutorMarkdown(source: request.interrupted, streaming: true)
                Button("继续回答") {
                    resend(retry.continuing(request.interrupted))
                }.disabled(request.isRunning)
            }
        }
        if !request.partial.isEmpty { TutorMarkdown(source: request.partial, streaming: true) }
        if !request.status.isEmpty {
            HStack {
                ProgressView().accessibilityHidden(true)
                let label = request.pending?.pdfQuestion != nil ? Text("正在处理单页 PDF 问答…", tableName: "TutorSinglePDF")
                    : Text(LocalizedStringKey(request.status))
                label.foregroundStyle(.secondary).accessibilityIdentifier("chat-progress")
            }
        }
    }
}

/// Keep the scroll observer outside the lazy rows so it still runs offscreen.
struct TutorTranscriptTracking: ViewModifier {
    let reader: ScrollViewProxy
    let request: TutorRequestState
    let errorText: String
    let turnCount: Int
    let threadID: UUID
    @Binding var following: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityIdentifier("chat-transcript")
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { value in
                if value.translation.height > 8 { following = false }
            })
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    Button { following = true; reader.scrollTo("latest") } label: {
                        Image(systemName: "arrow.down.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
                    }.padding(10).accessibilityLabel(Text("查看新内容", tableName: "Assistant"))
                }
            }
            .onChange(of: request.pending?.id) { _, next in
                if next != nil { following = true; reader.scrollTo("latest") }
            }
            .onChange(of: errorText) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: request.partial) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: turnCount, initial: true) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: threadID) { _, _ in if following { reader.scrollTo("latest") } }
    }
}
