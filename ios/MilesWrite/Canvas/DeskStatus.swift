import SwiftUI
import PencilKit

extension WritingDesk {
    var saveLabel: String {
        if board.status != .saved { return NSLocalizedString(board.status.rawValue, comment: "") }
        return String(localized: "已保存到本机")
    }

    @ViewBuilder func statusBar(width: CGFloat) -> some View {
        let failed = board.status == .failed
        HStack(spacing: 6) {
            if failed {
                let workspace = library.workspace, generation = account.generation
                FailedNotebookSaveActions(reason: board.saveFailure, retry: {
                    guard library.current.id == book.id, library.current.directory == book.directory,
                          library.workspace == workspace, account.generation == generation,
                          !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable,
                          board.status == .failed, board.saveFailure != .conflict else { return }
                    board.save()
                }, copy: {
                    guard library.current.id == book.id, library.current.directory == book.directory,
                          library.workspace == workspace, account.generation == generation,
                          !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    let value = try board.recoveryScene(for: book)
                    _ = try library.openRecoveryCopy(value, of: book, workspace: workspace)
                })
            } else if board.requiresReadRetry {
                Button { board.restore() } label: {
                    Label("重新读取笔记", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            } else {
                if board.status == .saved, !account.workspaceLocked, library.current == book {
                    DeskSavedFeedback(book: book, savedEdition: board.savedContentRevision,
                        drive: account.hasSource && account.backupEnabled ?
                            DeskDriveFeedback(conflict: account.conflictingItems > 0 || account.remoteBoard != nil,
                                              paused: account.syncPaused, syncing: account.syncing) : nil,
                        driveDetail: account.backupMessage)
                } else {
                    Text(verbatim: saveLabel).lineLimit(2).multilineTextAlignment(.center)
                }
                Menu {
                    Button("适合页面", systemImage: "arrow.up.left.and.arrow.down.right") { board.fitPages() }
                } label: {
                    Text("\(board.zoomPercent)%").monospacedDigit().fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("缩放")
                 .accessibilityValue(Text("\(board.zoomPercent)%"))
            }
        }
        .font(.caption).padding(.horizontal, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: width, minHeight: 44)
        .accessibilityIdentifier("view-zoom")
        .accessibilityValue(Text(verbatim: failed ? board.saveFailure.guidance : String(board.zoomPercent)))
    }

    var centerInkButton: some View {
        Button { board.centerOnFirstInk(animated: !reduceMotion && !lowPower) } label: {
            Image(systemName: "scope").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("居中到第一笔").accessibilityIdentifier("center-first-ink")
        .disabled(!board.ready)
    }

    func history(compact: Bool) -> some View {
        HStack(spacing: 0) {
            Button { board.undo() } label: { DeskIcon("undo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .modifier(InkHistoryAvailability(ink: board.inkControls, action: .undo)).accessibilityLabel("撤销").accessibilityIdentifier("undo-action")
            Button { board.redo() } label: { DeskIcon("redo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .modifier(InkHistoryAvailability(ink: board.inkControls, action: .redo)).accessibilityLabel("重做").accessibilityIdentifier("redo-action")
            if !compact { centerInkButton }
        }.padding(2).contentShape(Capsule()).deskMaterial()
    }

    func pdfPageInsertionStatus(_ pending: DeskPDFPageInsertion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: pending.candidate.block.title).lineLimit(1)
            if pending.status == .inserting {
                ProgressView("正在处理…")
            } else if tutorUI.visible {
                Text("按页导入已暂停。请先查看草稿，点助教右上角的 × 关闭助教，再重试。", tableName: "Documents")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("PDF 还未放入笔记。请完成当前操作后再试。", tableName: "Documents")
            }
            HStack(spacing: 16) {
                Button(role: .cancel) { cancelPDFPageInsertion(pending.selection.id) } label: {
                    Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("pdf-import-retry-cancel")
                if pending.status == .retry {
                    // A collapsed tutor still owns its session. Leave closing it
                    // to the student, and retry only on a separate explicit tap.
                    if !tutorUI.visible {
                        Button { retryPDFPageInsertion(pending.selection.id) } label: {
                            Text("重试").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("pdf-import-retry")
                    } else if tutorUI.collapsed {
                        Button {
                            guard tutorUI.visible, tutorUI.collapsed,
                                  imports.pages?.selection.id == pending.selection.id else { return }
                            showTutor(auto: false)
                        } label: {
                            Text("展开助教", tableName: "Documents")
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("pdf-import-show-tutor")
                    }
                }
            }.buttonStyle(.borderless).font(.subheadline.weight(.medium))
        }
        .font(.footnote).padding(.horizontal, 12).padding(.vertical, 6)
        .deskGlass(radius: 16)
    }
}

// This is service activity, not evidence that Drive has this edition of this notebook.
enum DeskDriveFeedback: Equatable {
    case enabled, syncing, paused, attention
    init(conflict: Bool, paused: Bool, syncing: Bool) {
        self = conflict ? .attention : paused ? .paused : syncing ? .syncing : .enabled
    }
    var label: String {
        switch self {
        case .enabled: String(localized: "Drive 同步已开启", table: "Settings")
        case .syncing: String(localized: "Drive 正在同步", table: "Settings")
        case .paused: String(localized: "Drive 同步已暂停", table: "Settings")
        case .attention: String(localized: "Drive 需要处理", table: "Settings")
        }
    }
}

struct DeskReceiptTicket: Equatable {
    let book: Notebook
    let savedEdition: Int
    let identity: UUID
    let owner: ICloudBackupOwner
    let revision: UUID
    let working: Bool

    func receipt(from checked: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt)?) -> ICloudAutoBackup.LocalReceipt {
        guard let checked, checked.0 == self else { return .unavailable }
        return checked.1
    }
}

private struct DeskSavedFeedback: View {
    let book: Notebook
    let savedEdition: Int
    let drive: DeskDriveFeedback?
    let driveDetail: String
    @EnvironmentObject private var backup: ICloudAutoBackup
    @Environment(\.scenePhase) private var phase

    @State private var checked: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt)?
    private var ticket: DeskReceiptTicket? {
        guard backup.enabled, let owner = backup.owner, backup.accountFailure == nil, phase == .active else { return nil }
        return DeskReceiptTicket(book: book, savedEdition: savedEdition, identity: backup.identityVersion,
                                 owner: owner, revision: backup.receiptRevision, working: backup.working)
    }

    var body: some View {
        let expected = ticket
        let receipt = expected?.receipt(from: checked) ?? .unavailable
        let local = String(localized: "已保存到本机")
        let cloud: String? = if !backup.enabled { nil } else {
            switch receipt {
            case .confirmed: String(localized: "本版获 iCloud 确认", table: "Settings")
            case .unconfirmed: String(localized: "本版未获 iCloud 确认", table: "Settings")
            case .unavailable: String(localized: "本版 iCloud 状态未核实", table: "Settings")
            }
        }
        let labels = [cloud, drive?.label].compactMap { $0 }
        Group {
            if labels.isEmpty {
                Text(verbatim: local).lineLimit(2).multilineTextAlignment(.center)
            } else {
                Menu {
                    Text(verbatim: local)
                    if let cloud { Text(verbatim: cloud) }
                    if case .confirmed(let date) = receipt {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    }
                    if let drive {
                        Section {
                            Text(verbatim: drive.label)
                            Text(String(localized: "Drive 同步状态不代表本版已备份。", table: "Settings"))
                            if !driveDetail.isEmpty { Text(verbatim: driveDetail) }
                        } header: { Text(verbatim: "Google Drive") }
                    }
                } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: local).lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: labels.joined(separator: " · ")).fixedSize()
                            HStack(spacing: 3) {
                                if cloud != nil { Image(systemName: "icloud") }
                                if drive != nil { Image(systemName: "arrow.triangle.2.circlepath") }
                                Image(systemName: "chevron.down")
                            }
                        }.foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: ([local] + labels).joined(separator: " · ")))
                .accessibilityIdentifier("desk-save-details")
                .privacySensitive()
            }
        }
        .task(id: expected) {
            guard let expected else { checked = nil; return }
            let result = await backup.editorReceipt(for: book)
            guard !Task.isCancelled, ticket == expected else { return }
            checked = (expected, result)
        }
    }
}

// Evaluate Observation inside the leaf modifier, not inside the surrounding
// GeometryReader or toolbar builder. Each button follows only its own edge.
struct InkHistoryAvailability: ViewModifier {
    enum Action { case undo, redo }

    let ink: CanvasInkControlState
    let action: Action

    func body(content: Content) -> some View {
        let available = action == .undo ? ink.canUndo : ink.canRedo
        content.disabled(!available)
            .accessibilityHint(Text(verbatim: ink.historyBarrier?.hint ?? ""))
    }
}

private struct FailedNotebookSaveActions: View {
    let reason: CanvasController.SaveFailure
    let retry: () -> Void
    let copy: () throws -> Void
    @State private var failure: String?
    var body: some View {
        Menu {
            Text(verbatim: reason.guidance)
            if reason != .conflict { Button("重试保存", action: retry) }
            Button("另存副本并打开") {
                do { try copy() } catch {
                    if (error as? CocoaError)?.code == .userCancelled {
                        failure = String(localized: "请先结束正在进行的编辑、手势或录音，再另存副本。", table: "Canvas")
                    } else {
                        failure = String(localized: "未能保存副本。请保留当前笔记，不要退出应用。", table: "Canvas")
                    }
                }
            }
        } label: {
            Label("处理保存失败", systemImage: "exclamationmark.circle")
                .foregroundStyle(.red).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("notebook-save-recovery")
        .alert("恢复副本", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(verbatim: failure ?? "") }
    }
}
