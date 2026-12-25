import Foundation
import CryptoKit

/// Recording cues use fractional seconds and a transcript tab, never a document page.
struct RecordingLocation: Codable, Equatable {
    let time: Double
    let summary: Bool
}

/// Evidence for a visible, explicitly saved graph formula, not a generated explanation.
struct GraphFormulaLocation: Codable, Equatable {
    let layerID: UUID
    let expression: String
    let name: String

    init?(_ layer: GraphLayer) {
        guard layer.kind == .formula, !layer.hidden, !layer.text.isEmpty else { return nil }
        layerID = layer.id
        expression = layer.text
        name = layer.label
    }

    var searchableText: String { name.isEmpty ? expression : name + " · " + expression }

    func resolves(in block: BoardBlock) -> Bool {
        guard block.kind == .image, let layer = block.mathGraph?.layers.first(where: { $0.id == layerID })
        else { return false }
        return GraphFormulaLocation(layer) == self
    }
}

/// A return-to-result witness for indexed scan text, not a second OCR record.
enum SearchScanFragment: Equatable {
    case exact(Data)
    // Semantic passages and OCR alternatives can represent only a portion
    // of a row. They can open the right page, but cannot restore a result.
    case unverifiable

    fileprivate init(text: String) {
        self = .exact(Data(SHA256.hash(data: Data(text.utf8))))
    }
}

struct SearchHit: Identifiable {
    let id = UUID()
    let book: Notebook
    let snippet: String
    let label: String
    let point: CGPoint
    let block: String?
    let page: Int?
    var questionSheet: QuestionSheetAnchor?
    var approximate = false
    var relevance: Double?
    var bounds: CGRect?
    var recording: RecordingLocation?
    var graphFormula: GraphFormulaLocation?
    var scanFragment: SearchScanFragment?
    var isBlockTitle = false

    static func indexed(_ row: BoardSearchIndex.Entry, book: Notebook, snippet: String,
                        recognize: Bool, approximate: Bool = false, relevance: Double? = nil) -> SearchHit {
        // Scan-PDF rows share the attachment centre; unlike recognised pen
        // strokes they do not have individual bounds. Identify the full
        // existing entry, not the possibly identical display excerpt.
        let scanned = recognize && row.block != nil && row.page != nil && row.bounds == nil &&
            row.localRecording != true && row.recording == nil && row.graphFormula == nil
        let fragment: SearchScanFragment? = if !scanned { nil }
        else if approximate || relevance != nil || row.boundary != nil { .unverifiable }
        else { SearchScanFragment(text: row.text) }
        return SearchHit(book: book, snippet: snippet, label: row.label, point: row.point,
                         block: row.block, page: row.page, approximate: approximate, relevance: relevance,
                         bounds: row.bounds, recording: row.recording, graphFormula: row.graphFormula,
                         scanFragment: fragment, isBlockTitle: row.isBlockTitle == true)
    }

    /// Exact results from a later book can displace an earlier approximate hit.
    static func ranked(_ existing: [SearchHit], adding batch: [SearchHit], limit: Int) -> [SearchHit] {
        let all = existing + batch
        let primary = all.filter { !$0.approximate }
        let fuzzy = all.filter { $0.approximate && $0.relevance == nil }
        let related = all.filter { $0.relevance != nil }.sorted { ($0.relevance ?? 0) > ($1.relevance ?? 0) }
        return Array((primary + fuzzy + related).prefix(limit))
    }
}

extension BoardSearchIndex {
    struct Entry: Codable, Equatable {
        let text: String, label: String
        var point: CGPoint
        var block: String?
        var page: Int?
        var localRecording: Bool?
        var recording: RecordingLocation?
        var alternatives: [String] = []
        var bounds: CGRect?
        var boundary: Int?
        var graphFormula: GraphFormulaLocation?
        var isBlockTitle: Bool?
    }
}
