import PencilKit
import SwiftUI

extension CanvasController {
    private var historyLayoutBarrier: CanvasInkControlState.HistoryBarrier? {
        if committingNotebookEdit { return .transaction }
        if zoomingBoard { return .zoom }
        if moving != nil || transformSource != nil { return .object }
        return nil
    }

    func refreshHistoryLayoutEdge() { inkControls.updateLayoutBarrier(historyLayoutBarrier) }

    // Refuse a transiently unsafe history request before UndoManager pops the
    // inverse. Finishing typing still checkpoints the IME exactly as before.
    private func prepareHistoryNavigation() -> Bool {
        tutorWriting.pause()
        guard CanvasInkControlState.HistoryBarrier.current(ink: inkBusy, recording: voice.locked,
                                                           layout: historyLayoutBarrier) == nil else { return false }
        finishCanvasText()
        captureNativeChanges()
        guard !hasUnreportedInk else { return false }
        inkSelection = nil
        return true
    }

    func undo() {
        guard prepareHistoryNavigation() else { return }
        history.undo(); updateHistory()
    }
    func redo() {
        guard prepareHistoryNavigation() else { return }
        history.redo(); updateHistory()
    }

    @objc func historyEvent() { updateHistory() }

    func updateHistory() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let undo = self.history.canUndo || self.inlineText?.hasChanges == true
            let redo = self.history.canRedo && self.inlineText?.hasChanges != true
            self.inkControls.updateHistory(undo: undo, redo: redo)
        }
    }
}
