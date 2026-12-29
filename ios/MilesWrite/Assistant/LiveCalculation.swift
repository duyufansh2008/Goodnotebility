import SwiftUI

/// Decimal arithmetic on plain numbers only. No expression evaluation or implicit units.
struct LiveCalculation: Equatable {
    let expression:String
    let matches:Bool
    var inputs = [String]()

    static func number(_ token:String) -> Decimal? {
        let text = token.tutorTrim.replacingOccurrences(of:" ",with:"")
        guard text.wholeMatch(of: /(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?/) != nil, text.count <= 19 else { return nil }
        return Decimal(string:text.replacingOccurrences(of:",",with:""),locale:Locale(identifier:"en_US_POSIX"))
    }
    static func check(_ raw:String) -> Self? {
        guard let m = raw.tutorTrim.wholeMatch(of: /([0-9,. ]+)\s*([+\-−×÷*\/])\s*([0-9,. ]+)\s*=\s*([0-9,. ]+)/),
              let a = number(String(m.1)), let b = number(String(m.3)), let answer = number(String(m.4)) else { return nil }
        let result:Decimal
        switch m.2 {
        case "+": result = a+b
        case "-", "−": result = a-b
        case "÷", "/":
            guard b != 0 else { return nil }
            result = a/b
        default: result = a*b
        }
        return Self(expression:raw,matches:result == answer)
    }

    static func row(_ rows:[[String]],at i:Int) -> Self? {
        guard rows.indices.contains(i), rows[i].count >= 2 else { return nil }
        let name = LiveIntent.compact(rows[i][0])
        let keys:[[String]]
        switch name {
        case "netsales","销货净额","銷貨淨額","淨銷貨額","净销售额":
            keys = [["sales","銷貨","销货","销售额"],["returnsinwards","salesreturns","銷貨退回","销货退回"]]
        case "grossprofit","毛利":
            keys = [["netsales","銷貨淨額","销货净额","淨銷貨額","净销售额"],["costofgoodssold","totalcostofgoodssold","costofsales","銷貨成本","销货成本"]]
        default: return nil
        }
        var labels = [String](), amounts = [String]()
        for alternatives in keys {
            let hits = rows.prefix(i).filter { row in
                let key = LiveIntent.compact(row.first ?? "")
                return alternatives.contains(key) || alternatives.contains(where:{ "less"+$0 == key })
            }
            guard hits.count == 1, let hit = hits.first, let label = hit.first, let amount = hit.last else { return nil }
            amounts.append(amount.trimmingCharacters(in:CharacterSet(charactersIn:"()$ （）")))
            labels.append(label)
        }
        guard let total = rows[i].last,
              var calculation = check(amounts.joined(separator:" − ")+" = "+total) else { return nil }
        calculation.inputs = zip(labels,amounts).map { $0.0 + "  " + $0.1 }
        return calculation
    }
}

struct LiveWorking: View {
    let value:LiveCalculation
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            ForEach(value.inputs.indices,id:\.self) { i in Text(verbatim:value.inputs[i]) }
            Text(verbatim:value.expression).fontWeight(.semibold)
            Label(value.matches ? String(localized:"算式相符",table:"Assistant") :
                    String(localized:"计算结果待核对",table:"Assistant"),
                  systemImage:value.matches ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(value.matches ? Color.teal : Color.orange)
        }.monospacedDigit().font(.footnote).padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
    }
}
