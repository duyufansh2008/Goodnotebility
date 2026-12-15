import Foundation

// No scripting or spreadsheet references. Bounds on both the source and the syntax tree
// keep expressions received from a file or a tutor subject to the same limits.
struct GraphError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { NSLocalizedString(reason, comment: "") }
}

indirect enum GraphExpression {
    case number(Double)
    case x, y
    case parameter(String)
    case unary(String, GraphExpression)
    case binary(Character, GraphExpression, GraphExpression)

    func value(_ x: Double, _ y: Double = 0, _ parameters: [String: Double] = [:], _ degrees: Bool = false) -> Double {
        switch self {
        case .number(let n): return n
        case .x: return x
        case .y: return y
        case .parameter(let key): return parameters[key] ?? .nan
        case .unary(let op, let a):
            let n = a.value(x, y, parameters, degrees)
            guard n.isFinite else { return .nan }
            let angle = degrees ? n * .pi / 180 : n
            switch op {
            case "-": return -n
            case "sin": return sin(angle)
            case "cos": return cos(angle)
            case "tan": return abs(cos(angle)) < 1e-12 ? .nan : tan(angle)
            case "sqrt": return sqrt(n)
            case "abs": return abs(n)
            case "ln": return log(n)
            case "log": return log10(n)
            case "exp": return exp(n)
            default: return .nan
            }
        case .binary(let op, let a, let b):
            let u = a.value(x, y, parameters, degrees)
            let v = b.value(x, y, parameters, degrees)
            guard u.isFinite, v.isFinite else { return .nan }
            switch op {
            case "+": return u + v
            case "-": return u - v
            case "*": return u * v
            case "/": return v == 0 ? .nan : u / v
            case "^": return u == 0 && v == 0 ? .nan : pow(u, v)
            default: return .nan
            }
        }
    }

    var names: Set<String> {
        switch self {
        case .number: return []
        case .x: return ["x"]
        case .y: return ["y"]
        case .parameter(let s): return [s]
        case .unary(_, let child): return child.names
        case .binary(_, let a, let b): return a.names.union(b.names)
        }
    }

    // Coefficients c,b,a. Never infer a polynomial from three sampled values.
    func polynomial(_ p: [String: Double], _ degrees: Bool) -> [Double]? {
        if !names.contains("x") {
            let n = value(0, 0, p, degrees)
            return n.isFinite ? [n, 0, 0] : nil
        }
        switch self {
        case .x: return [0, 1, 0]
        case .unary("-", let a): return a.polynomial(p, degrees)?.map { -$0 }
        case .binary(let op, let a, let b):
            guard let u = a.polynomial(p, degrees), let v = b.polynomial(p, degrees) else { return nil }
            if op == "+" || op == "-" { return (0..<3).map { u[$0] + (op == "+" ? v[$0] : -v[$0]) } }
            if op == "/", v[0] != 0, v[1] == 0, v[2] == 0 { return u.map { $0 / v[0] } }
            if op == "^", v == [1, 0, 0] { return u }
            if op == "*" || (op == "^" && v == [2, 0, 0]) {
                let w = op == "*" ? v : u
                if u[2] * w[2] != 0 || u[1] * w[2] + u[2] * w[1] != 0 { return nil }
                let quadratic = u[0] * w[2] + u[1] * w[1] + u[2] * w[0]
                return [u[0] * w[0], u[0] * w[1] + u[1] * w[0], quadratic]
            }
            return nil
        default: return nil
        }
    }
}

struct GraphParser {
    private var tokens: [Character]
    private var i = 0
    private var nodes = 0
    private var depth = 0
    private var here: Character { i < tokens.count ? tokens[i] : "\0" }
    private var error: GraphError {
        GraphError(String(format: NSLocalizedString("请检查第 %lld 个字符附近的数学符号。", comment: ""), Int64(i + 1)))
    }
    static func normalize(_ source: String) -> String {
        var s = source.lowercased().filter { !$0.isWhitespace && $0 != "$" }
        for (a, b) in [
            ("−", "-"), ("–", "-"), ("×", "*"), ("·", "*"), ("÷", "/"), ("²", "^2"), ("³", "^3"),
            ("π", "pi"), ("√", "sqrt"), ("（", "("), ("）", ")"), ("＝", "="), ("≤", "<="), ("≥", ">="),
            ("\\left", ""), ("\\right", ""), ("\\times", "*"), ("\\cdot", "*"), ("\\div", "/"),
            ("\\leq", "<="), ("\\geq", ">="), ("\\le", "<="), ("\\ge", ">="), ("\\,", ""), ("\\", ""),
        ] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        for _ in 0..<10 where s.contains("frac{") {
            s = s.replacingOccurrences(of: #"\^\{([^{}]+)\}"#, with: "^($1)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"sqrt\{([^{}]+)\}"#, with: "sqrt($1)", options: .regularExpression)
            s = s.replacingOccurrences(
                of: #"frac\{([^{}]+)\}\{([^{}]+)\}"#, with: "(($1)/($2))", options: .regularExpression)
        }
        var vertical = false
        return s.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
            .map { ch -> String in
                if ch != "|" { return String(ch) }
                vertical.toggle()
                return vertical ? "abs(" : ")"
            }.joined()
    }
    init(_ s: String) { tokens = Array(s) }
    static func read(_ s: String) throws -> GraphExpression {
        guard !s.isEmpty, s.utf8.count <= 320, !s.contains("\0") else { throw GraphError("请检查公式长度。") }
        var parser = GraphParser(s)
        let root = try parser.sum()
        guard parser.i == parser.tokens.count else { throw parser.error }
        return root
    }
    static func scalar(_ s: String) -> Double? {
        guard s.utf8.count <= 64, let tree = try? read(normalize(s)), tree.names.isEmpty else { return nil }
        let n = tree.value(0)
        return n.isFinite && abs(n) <= 1e9 ? n : nil
    }
    private mutating func sum() throws -> GraphExpression {
        var lhs = try product()
        while here == "+" || here == "-" {
            let op = here
            i += 1
            lhs = .binary(op, lhs, try product())
        }
        return lhs
    }
    private mutating func product() throws -> GraphExpression {
        var lhs = try unary()
        while here == "*" || here == "/" || here == "(" || here.isLetter {
            let op = here
            if op == "*" || op == "/" { i += 1 }
            lhs = .binary(op == "/" ? "/" : "*", lhs, try unary())
        }
        return lhs
    }
    private mutating func unary() throws -> GraphExpression {
        nodes += 1
        depth += 1
        defer { depth -= 1 }
        guard nodes <= 80, depth <= 20 else { throw error }
        if here == "+" || here == "-" {
            let negative = here == "-"
            i += 1
            let rhs = try unary()
            return negative ? .unary("-", rhs) : rhs
        }
        var atom = try base()
        if here == "^" {
            i += 1
            atom = .binary("^", atom, try unary())
        }
        return atom
    }
    private mutating func base() throws -> GraphExpression {
        if here == "(" {
            i += 1
            let rhs = try sum()
            guard here == ")" else { throw error }
            i += 1
            return rhs
        }
        if here.isNumber || here == "." {
            let start = i
            while here.isNumber || here == "." { i += 1 }
            if here == "e", i + 2 < tokens.count, ["+", "-"].contains(tokens[i + 1]), tokens[i + 2].isNumber {
                i += 2
                while here.isNumber { i += 1 }
            }
            guard let n = Double(String(tokens[start..<i])), n.isFinite else { throw error }
            return .number(n)
        }
        for name in ["sqrt", "sin", "cos", "tan", "log", "ln", "exp", "abs", "pi"] where tokens[i...].starts(with: name) {
            i += name.count
            if name == "pi" { return .number(.pi) }
            if here == "(" { return .unary(name, try base()) }
            return .unary(name, try unary())
        }
        guard "xyabckmnhpqe".contains(here) else { throw error }
        let ch = here
        i += 1
        switch ch {
        case "x", "q": return .x
        case "y", "p": return .y
        case "e": return .number(exp(1.0))
        default: return .parameter(String(ch))
        }
    }
}

struct GraphRule {
    enum Axis { case horizontal, vertical, implicit }
    let tree: GraphExpression
    var axis = Axis.horizontal
    var relation = "="
    var parameters: Set<String> { tree.names.subtracting(["x", "y"]) }
    var strict: Bool { relation == ">" || relation == "<" }
    var shaded: Bool { relation != "=" }
    var above: Bool { relation.hasPrefix(">") }

    init(_ source: String) throws {
        guard source.utf8.count <= 240 else { throw GraphError("公式过长。") }
        let text = GraphParser.normalize(source)
        let sign = ["<=", ">=", "=", ">", "<"].first { text.contains($0) }
        let sides = sign.map { text.components(separatedBy: $0) } ?? ["y", text]
        guard sides.count == 2 else { throw GraphError("每行请输入一个关系式。") }
        relation = sign ?? "="
        let rhs = try GraphParser.read(sides[1])
        if ["y", "p", "f(x)"].contains(sides[0]), !rhs.names.contains("y") {
            tree = rhs
        } else if ["x", "q"].contains(sides[0]), !rhs.names.contains("x") {
            axis = .vertical
            tree = rhs
        } else {
            guard sign != nil else { throw GraphError("请输入等式或不等式。") }
            let lhs = try GraphParser.read(sides[0])
            tree = .binary("-", lhs, rhs)
            axis = .implicit
        }
        guard parameters.count <= 4 else { throw GraphError("每条曲线最多使用四个参数。") }
        if parameters.isEmpty && tree.names.isEmpty && !tree.value(0).isFinite {
            throw GraphError("表达式无定义。")
        }
    }
}

extension GraphExpression {
    private var replacingY: GraphExpression {
        switch self {
        case .y: return .x
        case .unary(let op, let a): return .unary(op, a.replacingY)
        case .binary(let op, let a, let b): return .binary(op, a.replacingY, b.replacingY)
        default: return self
        }
    }

    func separable(_ p: [String: Double], _ degrees: Bool) -> ([Double], [Double])? {
        if !names.contains("y"), let x = polynomial(p, degrees) { return (x,[0,0,0]) }
        if !names.contains("x"), let y = replacingY.polynomial(p, degrees) { return ([0,0,0],y) }
        guard case .binary(let op, let a, let b) = self, op == "+" || op == "-",
              let u = a.separable(p, degrees), let v = b.separable(p, degrees) else { return nil }
        let sign = op == "+" ? 1.0 : -1.0
        return ((0..<3).map { u.0[$0]+sign*v.0[$0] }, (0..<3).map { u.1[$0]+sign*v.1[$0] })
    }
}

// NSCache serializes access. All published rules are immutable value snapshots.
extension GraphRule {
    private final class Parsed {
        let result: GraphRule
        init(_ rule: GraphRule) { result = rule }
    }
    private nonisolated(unsafe) static let rules: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 96
        return cache
    }()
    static func cached(_ source: String) -> GraphRule? {
        if let found = rules.object(forKey: source as NSString) { return found.result }
        guard let parsed = try? GraphRule(source) else { return nil }
        rules.setObject(Parsed(parsed), forKey: source as NSString)
        return parsed
    }
}
