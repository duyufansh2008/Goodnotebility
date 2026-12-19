import SwiftUI
import UniformTypeIdentifiers
import PencilKit

extension WritingDesk {
    @ViewBuilder
    func sheet(_ target: DeskPanel) -> some View {
        switch target {
        case .journal: WebJournal(account: account, notebooks: library.books.filter { !$0.archived })
        case .tidy:
            if let ink = board.inkSelection {
                TidySelection(layout: board.layoutForSelection(ink)) { result in
                    board.arrangeSelection(ink, result: result)
                }
            }
        case .plot:
            if let plot = pending.diagram?.plot {
                TutorPlotEditor(plot: plot) { updated in
                    guard !account.workspaceLocked, library.current.id == book.id,
                          board.ready, board.blocks.contains(pending) else { throw TutorError("资料已改变，请重新提问") }
                    var replacement = pending
                    replacement.diagram = updated.diagram
                    replacement.data = updated.data
                    replacement.thumbnail = nil
                    guard replacement.valid else { throw TutorError() }
                    board.apply(replacement, centerNew: false)
                }
            }
        case .equation:
            if let ink = board.inkSelection {
                EquationSheet(ink: ink, book: book, explain: {
                    if let focus = TutorFocus(ink) { showTutor(auto: false, focus: focus) }
                }, insert: { source in
                    let box = ink.bounds
                    let frame = CGRect(x: box.minX, y: box.maxY + 16, width: max(330, min(box.width, 680)), height: 138)
                    board.apply(BoardBlock(kind: .text, title: String(source.prefix(36)), frame: frame,
                                           text: "$$" + source + "$$", size: 24), centerNew: false)
                }, graph: { source in
                    graphLaunch = GraphLaunch(formula:source)
                })
            }
        case .recognition:
            if let selected = board.inkSelection {
                let box = selected.bounds
                InkRecognition(book: book, drawing: selected, rect: box, title: { suggestedTitle = $0 }) { text in
                    let rect = CGRect(x: box.minX, y: box.maxY + 14,
                                      width: max(220, min(760, box.width)), height: max(60, box.height))
                    board.apply(BoardBlock(kind: .text, title: String(text.prefix(32)), frame: rect,
                                           text: text, color: board.tools.textColor ?? "#282828",
                                           size: board.tools.textSize ?? 20), centerNew: false)
                }
            }
        case .search:
            BoardSearch(books: library.books, current: book, document: board.activeBlock, navigate: { book, destination, resume in
                searchSelection = (book, destination, resume)
            }, ask: { showLibrary = false; showTutor(auto: false) }, initialQuery: shortcutQuery, resume: searchResume)
        case .editor:
            NavigationStack {
                BlockEditor(block: $pending)
                    .safeAreaInset(edge: .bottom) {
                        if pending.kind == .text && pending.text.utf16.count > 16_000 {
                            Text("文字超过 16000 字符").font(.footnote).foregroundStyle(.red).padding()
                        }
                    }
                    .navigationTitle(pending.kind == .text ? "文字" : "表格")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { panel = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                if pending.kind == .text && pending.title.tutorTrim.isEmpty { pending.title = String(pending.text.prefix(32)) }
                                board.apply(pending)
                                panel = nil
                            }.disabled(!pending.valid || (pending.kind == .text && (pending.text.isEmpty || pending.text.utf16.count > 16_000)))
                        }
                    }
            }
        case .pages: NotePageList(board: board)
        case .importFile:
            if let selection = fileImportSelection {
                BoardFilePicker { url in
                    #if DEBUG && targetEnvironment(simulator)
                    DeskFileImportTrace.record(url == nil ? .callbackEmpty : .callbackPicked)
                    #endif
                    guard panel == .importFile, var pending = fileImportSelection,
                          pending.receive(url, id: selection.id) else {
                        #if DEBUG && targetEnvironment(simulator)
                        DeskFileImportTrace.record(panel == .importFile ? .callbackStale : .callbackPanelClosed)
                        #endif
                        return
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    DeskFileImportTrace.record(.callbackAccepted)
                    #endif
                    fileImportSelection = pending
                    panel = nil
                }.ignoresSafeArea()
            }
        case .backupFolder, .restoreBackup:
            let restore = target == .restoreBackup
            let pickerID = backupPickerID
            BoardFilePicker(types: restore ? [UTType(exportedAs: "bar.miles.write.board")] : [.folder], asCopy: false) { url in
                completeFileBackup(url, restore: restore, pickerID: pickerID)
            }.ignoresSafeArea()
        case .driveV2Backup:
            if let ticket = backupTicket {
                DriveV2BackupPanel(makeBackup: { try await createDriveV2Backup(ticket) },
                                   list: { try await driveV2Entries(ticket, after: $0) },
                                   restore: { try await restoreDriveV2Backup($0, ticket: ticket) },
                                   cancel: cancelFileBackup)
            }
        case .previewBackup:
            if !account.workspaceLocked, library.current.id == book.id {
                BackupPreviewPanel { panel = nil }
                    .onChange(of: account.generation) { _, _ in panel = nil }
            }
        case .restoreLegacyBackup:
            let pickerID = backupPickerID
            BoardFilePicker(types: [UTType(filenameExtension: "mileswrite") ?? .data], asCopy: true) { url in
                completeLegacyFileRestore(url, pickerID: pickerID)
            }.ignoresSafeArea()
        case .excerpt:
            StudyPage(source: pending) { text in
                guard !account.workspaceLocked, board.ready, book.id == library.current.id,
                      board.blocks.contains(pending) else { return }
                let rect = CGRect(x: pending.frame.maxX + 24, y: pending.frame.minY,
                                  width: 380, height: min(1200, max(110, 65 + 28 * CGFloat(text.count / 16))))
                let excerpt = BoardBlock(kind: .text, title: String(text.prefix(32)), frame: rect,
                                         text: text, color: board.tools.textColor ?? "#282828", size: board.tools.textSize ?? 20)
                board.apply(excerpt, centerNew: false)
                board.go(to: excerpt.focusCenter)
            }
        case .paperMarkup:
            if #available(iOS 26, *) {
                PictureMarkup(source: pending) { output in
                    guard !account.workspaceLocked, book.id == library.current.id, board.ready,
                          board.blocks.contains(pending) else { throw DocumentError.invalid }
                    board.apply(output, centerNew: false)
                    board.go(to: output.focusCenter)
                }
            }
        case .scanner:
            let generation = account.generation
            ScanCamera { result in
                guard importStillCurrent(generation) else { return }
                importPickerDismissing = true
                panel = nil
                if let result { perform { placePDF(try result.get()) } }
            }.ignoresSafeArea()
        case .share:
            if let url = sharing { TutorShareSheet(url: url) }
        }
    }

    func panelDidDismiss() {
        importPickerDismissing = false
        #if DEBUG && targetEnvironment(simulator)
        DeskFileImportTrace.record(panel == nil ? .dismissCleared : .dismissPanelPresent)
        #endif
        if panel == nil { finishDeskFileImport() }
        shortcutQuery = ""
        searchResume = nil
        if let suggestedTitle {
            self.suggestedTitle = nil
            if !account.workspaceLocked && library.current.id == book.id {
                title = suggestedTitle
                rename = true
            }
        }
        cleanShare()
        // Opening a recording or document can present another sheet immediately.
        guard let selection = searchSelection else { return }
        searchSelection = nil
        guard !account.workspaceLocked else { return }
        if board.ready, book.id == selection.book.id {
            let id = selection.destination.block
            let previous = board.blocks.first { $0.id == id }
            searchOrigin = (board.boardCenter, board.canvas.zoomScale, previous?.id, previous?.page)
        }
        if openResult(selection.book, selection.destination) { studyReturn = .search(selection.resume) }
    }

    @discardableResult
    func openResult(_ book: Notebook, _ target: Destination) -> Bool {
        guard !book.archived, book.directory == library.current.directory,
              let entry = library.books.first(where: { $0.id == book.id && !$0.archived }), saveCurrent() else { return false }
        do {
            if library.current.id == entry.id && board.ready { navigate(target) }
            else {
                if library.current.id != entry.id { try library.open(entry) }
                destination = NotebookDestination(notebook: entry, value: target)
            }
            showLibrary = false
            return true
        } catch {
            board.issue = error.localizedDescription
            return false
        }
    }

}

struct TraceDetails: View {
    let board: CanvasController
    var body: some View {
        let trace = board.trace.last
        List {
            if let last = trace.samples.last {
                Section("最近一笔") {
                    LabeledContent("采样点", value: String(trace.samples.count))
                    LabeledContent("修正次数", value: String(board.trace.updateCount))
                    LabeledContent("压力", value: Double(last.force).formatted(.percent))
                    LabeledContent("倾角", value: degrees(last.altitude))
                    LabeledContent("方位角", value: degrees(last.azimuth))
                    LabeledContent("侧旋", value: degrees(last.roll))
                    CanvasPlot(samples: trace.samples).frame(height: 140)
                }
            } else { Text("在画板书写一笔后再查看。") }
            Text("折线表示实际采样的压力变化。预测点只用于实时预览。").font(.footnote)
        }.navigationTitle("采样与笔迹追踪")
    }
    private func degrees(_ angle: CGFloat) -> String { String(Int(angle * 180 / .pi)) + "°" }
}

private struct CanvasPlot: View {
    let samples: [InkSample]
    var body: some View {
        SwiftUI.Canvas { context, size in
            var path = Path()
            let step = max(1, samples.count / 1200)
            for i in stride(from: 0, to: samples.count, by: step) {
                let x = CGFloat(i) / CGFloat(max(1, samples.count - 1)) * size.width
                let point = CGPoint(x: x, y: size.height * (1 - samples[i].force))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 2)
        }
    }
}
