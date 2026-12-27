import Foundation

/// Reuse unambiguous rows from the last cited answer table without a network
/// request. Neither free prose nor a letter repeated in another section is a key.
struct TutorWritingChoices {
    struct Row {
        let answer: String
        let reason: String
    }
    let rows: [String:Row]
    let sources: Set<String>
    let turn: UUID

    init?(_ previous:TutorTurn) {
        guard let references = previous.references, !references.isEmpty else { return nil }
        turn = previous.id
        sources = Set(references.map { $0.blockID + "/" + String($0.page) })
        var found = [String:Row]()
        var seen = Set<String>()
        for raw in previous.answer.split(whereSeparator:\.isNewline).prefix(500) {
            let line = String(raw).tutorTrim.trimmingCharacters(in:CharacterSet(charactersIn:"|"))
            let parts = line.components(separatedBy:"|").map { $0.replacingOccurrences(of:"**",with:"").tutorTrim }
            guard parts.count >= 2, let n = Int(parts[0]), (1...999).contains(n) else { continue }
            let key = String(n)
            guard seen.insert(key).inserted else { found[key] = nil; continue }
            let answer = parts[1].uppercased().trimmingCharacters(in:CharacterSet(charactersIn:".()、"))
            let reason = parts.dropFirst(2).joined(separator:" · ")
            guard answer.count == 1, "ABCD".contains(answer), reason.count <= 500 else { continue }
            found[key] = Row(answer:answer,reason:reason)
        }
        guard !found.isEmpty else { return nil }
        rows = found
    }

    /// Only a single, unambiguous vertical column of choices in this question's
    /// band is eligible. A multi-column page is left for review.
    func match(_ leaf:TutorWritingLeaf, page:TutorWritingPage) -> [TutorWritingAnswer] {
        guard sources.contains(leaf.id) else { return [] }
        let area = leaf.area
        let numbers = page.numbers.sorted { $0.value.minY < $1.value.minY }
        var items = [TutorWritingAnswer]()
        for (i,number) in numbers.enumerated() {
            let (key,head) = number
            guard let row = rows[key], head.minX < area.minX + area.width*0.35 else { continue }
            let end = i+1 < numbers.count ? numbers[i+1].value.minY : area.maxY
            var choices = [String:CGRect]()
            var y = head.midY
            for letter in ["A","B","C","D"] {
                let options = (page.anchors[letter] ?? []).filter {
                    $0.midY > head.midY && $0.midY < end && abs($0.minX-head.minX) < area.width*0.19
                }
                guard options.count == 1, let option = options.first, option.midY > y,
                      abs((choices["A"] ?? option).minX-option.minX) < area.width*0.025 else { break }
                choices[letter] = option
                y = option.midY
            }
            guard choices.count == 4, let box = choices[row.answer] else { continue }
            let target = [Double((box.minX-area.minX)/area.width)*1000,Double((box.minY-area.minY)/area.height)*1000,
                          Double(box.width/area.width)*1000,Double(box.height/area.height)*1000]
            items.append(.init(id:key,target:target,quote:row.answer,mark:"circle",answer:row.answer,reason:row.reason))
        }
        return items
    }
}
