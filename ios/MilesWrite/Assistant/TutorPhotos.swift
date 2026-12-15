import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// File names are labels, never identities. Order photographs independently
/// of question ranking so that "second image" stays stable across follow-ups.
struct TutorPhotos {
    struct Item {
        let ref: Int
        let name: String
        let frame: CGRect
        let visible: Bool
    }

    private let ordered: [Item]
    private let numbers: [Int: Int]
    private let narrow: Bool
    private let targets: [Int]?
    private let excluded: Bool
    private let wantsAll: Bool
    private let checking: Bool

    init(_ entries: [Item], question: String, selected: Int? = nil) {
        let sorted = entries.sorted { (a: Item, b: Item) -> Bool in
            if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.ref < b.ref
        }
        ordered = sorted
        numbers = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.element.ref, $0.offset + 1) })
        let q = question.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil).lowercased()
        func contains(_ terms: [String]) -> Bool { terms.contains { q.contains($0) } }
        let ordinals = Self.ordinals(q)
        narrow = contains(["只看","仅看","僅看","只读","只讀","只用","单独","單獨","only ", "just this"])
        let plural = contains(["所有图","所有圖","所有照片","全部图","全部圖","全部照片","每张图","每張圖","每张照片","每張照片","这些图","這些圖",
                               "这些照片","這些照片","几张图","幾張圖","多张","多張","all images","all the images",
                               "all photos","these images","these photos","screenshots","compare images"]) ||
            ordinals.isEmpty && q.range(of: #"[2-9二两兩三四五六七八九十]\s*[张張幅](?:照|截|图|圖|片)"#, options: .regularExpression) != nil
        wantsAll = plural
        checking = contains(["题干","題幹","题目","題目","解题","解題","这题","這題","批改","做对","做對","写对","寫對",
                             "对吗","對嗎","对不对","對不對","正确吗","正確嗎","核对","核對","检查","檢查","检查答案","这道题","這道題","怎么做","怎麼做",
                             "交易资料","交易資料","question statement","check my","is this correct","grade my","problem statement"])
        excluded = contains(["不要看","不看","不用看","别看","別看","跳过","跳過","除外","只看截图","只看截圖",
                             "仅凭","僅憑","只根据","只根據","do not","don't","skip ","except ","exclude ","screen only"])
        let named = sorted.filter { !$0.name.isEmpty && q.contains($0.name.lowercased()) }
        // An explicit screenshot-only request also applies to a subsequent
        // inspect call, even if the model asks for a photograph by ref.
        if ordinals.isEmpty && contains(["不用看图","不用看圖","不要看图","不要看圖","不看图片","不看圖片",
                                         "不要看照片","不用看照片","只看截图","只看截圖","仅看截图","僅看截圖",
                                         "只根据截图","只根據截圖","screen only","screenshot only","only the screenshot",
                                         "do not read images","don't read images","do not inspect photos"]) {
            targets = []
        } else if !plural && !ordinals.isEmpty {
            targets = ordinals.compactMap { sorted.indices.contains($0 - 1) ? sorted[$0 - 1].ref : nil }
        } else if !plural && !named.isEmpty {
            targets = named.map(\.ref)
        } else if !plural, let selected, numbers[selected] != nil,
                  contains(["选中","選中","selected","只看这张","只看這張"]) {
            targets = [selected]
        } else { targets = nil }
    }

    private static func ordinals(_ q: String) -> [Int] {
        let forms = #"第\s*([一二两兩三四五六七八九十]|[0-9]{1,5})\s*[张張幅]|(?:图|圖|image|photo)\s*#?\s*([0-9]{1,5})(?![0-9])|\b(first|second|third|fourth|fifth)\s+(?:image|photo|screenshot)\b"#
        guard let pattern = try? NSRegularExpression(pattern: forms) else { return [] }
        let names = ["一":1,"二":2,"两":2,"兩":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9,"十":10,
                     "first":1,"second":2,"third":3,"fourth":4,"fifth":5]
        var result = [Int]()
        for match in pattern.matches(in: q, range: NSRange(q.startIndex..., in: q)) {
            for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
                let text = (q as NSString).substring(with: match.range(at: index))
                if let n = Int(text) ?? names[text], !result.contains(n) { result.append(n) }
            }
        }
        return result
    }

    func label(_ ref: Int, name: String, english: Bool) -> String {
        guard ordered.count > 1, let number = numbers[ref] else { return name }
        let suffix = (english ? " · Image " : " · 图 ") + "\(number)/\(ordered.count)"
        var shortened = name
        while shortened.utf16.count + suffix.utf16.count > 255 { shortened.removeLast() }
        return shortened + suffix
    }

    var count: Int { ordered.count }

    // Ordinary questions start with names and the screenshot. A request to
    // inspect a photograph can also resolve other parts of the same exercise.
    func requested(inspecting ref: Int? = nil, missingEvidence: Bool = false, read: Set<Int> = []) -> [Int] {
        let single: [Int] = ref.map { read.contains($0) ? [] : [$0] } ?? []
        if targets?.isEmpty == true { return [] }
        if excluded { return single.filter { !(targets?.contains($0) ?? false) } }
        if let targets { return targets.filter { !read.contains($0) } }
        guard !ordered.isEmpty else { return [] }
        guard !narrow || wantsAll else { return single }
        var result = [Int]()
        if wantsAll {
            result = ordered.map(\.ref)
        } else if checking || missingEvidence || ref != nil {
            let requestedName = ref.flatMap { id in ordered.first { $0.ref == id }?.name }
            let visible = Set(ordered.filter(\.visible).map(\.name))
            result = ordered.filter { item in
                item.ref == ref || item.name == requestedName ||
                    ((checking || missingEvidence) && (item.visible || visible.contains(item.name)))
            }.map(\.ref)
            if result.isEmpty && missingEvidence { result = ordered.map(\.ref) }
        }
        let unread = result.filter { !read.contains($0) }
        if missingEvidence && unread.isEmpty { return ordered.map(\.ref).filter { !read.contains($0) } }
        return unread
    }

    // The current capture and external attachments can precede the first board photo.
    static func attach(_ reads: [[String: Any]], to images: inout [String]) -> [[String: Any]] {
        reads.map { record in
            var entry = record
            if let image = entry.removeValue(forKey: "image") as? String {
                images.append(image)
                entry["imageNumber"] = images.count
            }
            return entry
        }
    }

    static func insufficient(_ answer: String) -> Bool {
        let a = answer.lowercased()
        return ["没看到","沒有看到","没有看到","未看到","看不到","只看到","只看见","没有完整","沒有完整","缺少题",
                "缺少題","资料不足","資料不足","信息不足","不完整","请补充","請補充","重新上传","重新上傳",
                "missing information","cannot see","can't see","only see","not visible","please upload",
                "not enough information","missing data"].contains { a.contains($0) }
    }
}
