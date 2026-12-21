import SwiftUI
import Observation
import PencilKit

@MainActor @Observable
final class DeskSearchState {
    var origin: (point: CGPoint, zoom: CGFloat, block: String?, page: Int?)?
    var selection: (book: Notebook, destination: Destination, resume: SearchResume)?
    var resume: SearchResume?
    var query = ""
}

extension WritingDesk {
    func searchPanel(currentBookOnly: Bool) -> some View {
        BoardSearch(books: library.books, current: book, document: board.activeBlock, navigate: { book, destination, resume in
            searchUI.selection = (book, destination, resume)
        }, ask: { showLibrary = false; showTutor(auto: false) }, initialQuery: searchUI.query, resume: searchUI.resume,
           initialArea: currentBookOnly ? .current : .all)
            .safeAreaInset(edge: .top, spacing: 0) { LiveSearchRecordingStatus(voice: board.voice) }
    }

    func openPendingSearchResult() {
        // Opening a recording or document can present another sheet immediately.
        guard let selection = searchUI.selection else { return }
        searchUI.selection = nil
        guard !account.workspaceLocked else { return }
        let previous = board.blocks.first { $0.id == selection.destination.block }
        let origin = board.ready && book.id == selection.book.id ?
            (board.boardCenter, board.canvas.zoomScale, previous?.id, previous?.page) : nil
        openResult(selection.book, selection.destination) {
            if let origin { searchUI.origin = origin }
            studyReturn = .search(selection.resume)
        }
    }
}

private struct LiveSearchRecordingStatus: View {
    @ObservedObject var voice: RecordingSession
    var body: some View {
        if voice.capturing {
            Group {
                if voice.paused { Label("已暂停", systemImage: "pause.circle") }
                else { Label("正在录音", systemImage: "record.circle") }
            }
            .font(.footnote).padding(4).accessibilityIdentifier("search-recording-status")
        }
    }
}
