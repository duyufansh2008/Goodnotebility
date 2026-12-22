import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct ScanCamera: UIViewControllerRepresentable {
    let finished: (Result<Data, Error>?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finished: finished) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scan = VNDocumentCameraViewController()
        scan.delegate = context.coordinator
        return scan
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    final class Delegate: NSObject, VNDocumentCameraViewControllerDelegate {
        let finished: (Result<Data, Error>?) -> Void
        init(finished: @escaping (Result<Data, Error>?) -> Void) { self.finished = finished }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finished(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finished(.failure(error))
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let document = PDFDocument()
            for i in 0..<scan.pageCount {
                guard let page = PDFPage(image: scan.imageOfPage(at: i)) else { finished(.failure(DocumentError.invalid)); return }
                document.insert(page, at: i)
            }
            guard let data = document.dataRepresentation() else { finished(.failure(DocumentError.invalid)); return }
            finished(.success(data))
        }
    }
}

/// Import a provider-owned copy, including cloud files and custom notebook extensions.
/// Presented through the desk's single sheet so an earlier hidden picker cannot consume the event.
struct BoardFilePicker: UIViewControllerRepresentable {
    var types: [UTType] = [.data, .content]
    var asCopy = true
    let finish: (URL?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Delegate: NSObject, UIDocumentPickerDelegate {
        let finish: (URL?) -> Void
        init(_ finish: @escaping (URL?) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
    }
}
