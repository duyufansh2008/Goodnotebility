import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main struct GraphChecks {
    static func checkSnapping() throws {
        var graph = MathGraph()
        graph.layers = [GraphLayer(kind: .point, points: [.init(1.28, 2.1)]),
                        GraphLayer(kind: .point, points: [.init(0.6, 0.5)], hidden: true)]
        let view = GraphViewport(graph, CGSize(width: 640, height: 480))
        let snap = GraphSnap(graph, view: view)
        precondition(snap.hit(.init(1.2, 2.18))?.point == GraphPoint(1.28, 2.1))
        precondition(snap.hit(.init(0.6, 0.5)) == nil)
        precondition(snap.hit(.init(0.22, -0.15))?.point == GraphPoint(0, 0))
        precondition(snap.hit(.init(2.2, 3.12), from: .init(0, 0), kind: .parabola)?.point == GraphPoint(2, 3))
        let edge = snap.hit(.init(0.15, 1.1), from: .init(0, 0), kind: .parabola)
        precondition(edge?.point == GraphPoint(0.15, 1))
        let a = GraphPoint(-1.5, -1.5)
        for kind in [GraphLayer.Kind.line, .segment] {
            let horizontal = snap.hit(.init(2.5, -1.42), from: a, kind: kind)
            precondition(horizontal?.point.y == a.y && horizontal?.target == .horizontal)
            let vertical = snap.hit(.init(-1.53, 2.5), from: a, kind: kind)
            precondition(vertical?.point.x == a.x && vertical?.target == .vertical)
            let diagonal = snap.hit(.init(2.42, 2.53), from: a, kind: kind)
            precondition(diagonal != nil && diagonal?.point.x == diagonal?.point.y && diagonal?.target == .diagonal)
        }
        let edited = GraphSnap(graph, view: view, excluding: graph.layers[0].id)
        precondition(edited.hit(.init(1.28, 2.1))?.target != .point)
        let market = MathGraph.market
        let marketView = GraphViewport(market, CGSize(width: 720, height: 480))
        let cross = GraphSnap(market, view: marketView).hit(.init(5.2, 5.1))
        precondition(cross?.target == .crossing && cross!.point.distance(.init(5,5)) < 1e-8)
        graph.tickX = 0.5
        precondition(GraphSnap(graph, view: view).hit(.init(2.63, 0.1))?.point == GraphPoint(2.5, 0))
    }

    static func checkSketches() throws {
        let shape = (0...150).map { i -> GraphPoint in
            let t = 2 * Double.pi * pow(Double(i) / 150, 1.7)
            let r = 3.0 + 0.065 * sin(7 * t)
            return .init(2 + r*cos(t), -1 + r*sin(t))
        }
        let circle = GraphLayer(kind: .sketch, points: shape, color: 3)
        let original = MathGraph(layers: [circle])
        let fit = try GraphSketch.preview(original, only: nil, count: nil)
        let result = fit.fits[0]
        precondition(result.shape == .circle && result.layer.equation == "(x-2)^2+(y+1)^2=9")
        precondition(result.center == .init(2,-1) && result.radii == .init(3,3))
        precondition(result.layer.color == circle.color && result.layer.showEquation == true)
        precondition(fit.graph.layers[0].hidden && !fit.overlay().layers[0].hidden)
        precondition(original.layers == [circle] && fit.graph.layers[0].points == shape)
        let saved = try GraphArchive(fit.graph)
        precondition(saved.graph == fit.graph)
        let echoed = try GraphProposal.read(fit.graph.tutorPayload().text, base: fit.graph).0
        precondition(echoed.layers[0].showEquation == true)
        let view = GraphViewport(fit.graph, .init(width: 640, height: 480))
        precondition(GraphFunction(result.layer, fit.graph)!.hitsContour(GraphPoint(5,-1), in: view))
        for n in [12,24,48] {
            let traced = try GraphSketch.preview(original, only: circle.id, count: n)
            let line = traced.fits[0].layer
            precondition(line.kind == .spline && line.points.count == n && line.showSamples == true)
            precondition(line.points.first == shape.first && line.points.last == shape.last)
            precondition(line.points.allSatisfy { abs($0.distance(.init(2,-1))-3) < 0.08 })
        }
        let elongated = GraphLayer(kind: .sketch, points: shape.reversed().map { GraphPoint($0.x*1.8,$0.y) })
        let oval = GraphSketch.recognize(elongated)
        precondition(oval?.shape == .ellipse && oval!.layer.valid)
        let arc = GraphLayer(kind: .sketch, points: Array(shape.suffix(52)))
        precondition(GraphSketch.recognize(arc)?.shape != .circle)
        let box = [GraphPoint(-2,-2),GraphPoint(2,-2),GraphPoint(2,2),GraphPoint(-2,2),GraphPoint(-2,-2)]
        let cornered = GraphLayer(kind: .sketch, points: GraphSketch.resample(box, count: 101))
        precondition(GraphSketch.recognize(cornered) == nil)
        let scribble = GraphLayer(kind: .sketch, points: shape + shape)
        precondition(GraphSketch.recognize(scribble) == nil)
        let point = GraphLayer(kind: .sketch, points: [.init(0,1), .init(0,1)])
        precondition(GraphSketch.recognize(point) == nil)
        let parabola = GraphLayer(kind: .sketch, points: (-50...50).map {
            let x = Double($0)/25
            return GraphPoint(x,2-x*x)
        })
        let quadratic = GraphSketch.recognize(parabola)
        precondition(quadratic?.shape == .parabola && quadratic!.layer.points[0].distance(.init(0,2)) < 0.01)
        let line = GraphLayer(kind: .sketch, points: [.init(1,1), .init(1.01,2), .init(1.02,4)])
        precondition(GraphSketch.recognize(line)?.layer.kind == .segment)
        let mixed = MathGraph(layers: [circle, cornered, line])
        let partial = try GraphSketch.preview(mixed, only: nil, count: nil)
        precondition(partial.skipped == 1 && partial.graph.layers[1] == cornered && partial.fits.count == 2)
        let single = try GraphSketch.preview(mixed, only: line.id, count: nil)
        precondition(single.graph.layers.first == circle && single.fits.count == 1)
        let hidden = GraphLayer(kind: .formula, text: "y=k*x", hidden: true)
        let slider = GraphParameter(value: 2, min: 0, max: 4, step: 0.01)
        let secret = MathGraph(layers: [line, hidden], parameters: ["k": slider])
        let suggestion = try GraphProposal.read(#"{"series":[{"equation":"y=x"}]}"#, base: secret).0
        let preserved = suggestion.preservingDrafts(from: secret)
        precondition(preserved.valid && preserved.parameters["k"] == slider)
    }

    static func checkSketchIntentAndInk() throws {
        let line = GraphLayer(kind: .sketch, points: (0...80).map { i -> GraphPoint in
            let x = Double(i)/8
            return GraphPoint(x, x + 0.1*sin(x*3) + (i == 80 ? 0.45 : 0))
        })
        let cross = GraphLayer(kind: .sketch, points: [.init(8,11),.init(9,11)])
        let stem = GraphLayer(kind: .sketch, points: [.init(8.5,11),.init(8.5,10)])
        let second = GraphLayer(kind: .sketch, points: [.init(0,2),.init(10,2)], color: 0)
        let input = MathGraph(layers: [line, second, cross, stem])
        let clean = try GraphSketch.preview(input, only: nil, count: nil)
        precondition(clean.fits.map(\.shape) == [.line, .line] && clean.skipped == 2)
        precondition(clean.graph.layers[2] == cross && clean.graph.layers[3] == stem)
        precondition(clean.fits.map(\.layer.color) == [GraphLayer.black, 0])
        let pts = clean.fits[0].layer.points
        precondition(abs((pts[1].y-pts[0].y)/(pts[1].x-pts[0].x) - 1) < 0.03)
        let forced = try GraphSketch.preview(input, only: stem.id, count: nil)
        precondition(forced.fits.count == 1 && forced.fits[0].layer.points == stem.points)
        let horizontal = GraphLayer(kind: .sketch, points: (-48...48).map { i -> GraphPoint in
            let t = Double(i) / 24
            return .init(3-t*t,t)
        })
        let side = GraphSketch.recognize(horizontal)
        precondition(side?.shape == .parabola && side?.layer.equation.hasPrefix("x=") == true)
        let ellipse = GraphLayer(kind: .sketch, points: (0...144).map { i -> GraphPoint in
            let t = Double(i)*Double.pi/72
            return .init(2 + 2.4*cos(t) - 0.6*sin(t), -1 + 1.8*cos(t) + 0.8*sin(t))
        })
        let rotated = GraphSketch.recognize(ellipse)
        precondition(rotated?.shape == .ellipse && rotated?.layer.valid == true)
        let rule = try GraphRule(rotated!.layer.text)
        precondition(abs(rule.tree.value(4.4, 0.8)) < 0.08)

        let response = #"{"series":[{"kind":"spline","points":[[0,0],[1,1.02],[2,2]]},{"equation":"y=x^2"}]}"#
        let explicit = try GraphProposal.read(response, base: MathGraph()).0
        precondition(explicit.layers[0].kind == .spline && explicit.layers.allSatisfy { $0.color == GraphLayer.black })
        let auto = try GraphProposal.read(response, base: MathGraph(), color: 3, tidySketch: true).0
        precondition(auto.layers[0].kind == .segment && auto.layers.allSatisfy { $0.color == 3 })
        let retained = try GraphProposal.read(response, base: explicit, color: 4, tidySketch: true).0
        precondition(retained.layers == explicit.layers)
        precondition(MathGraph.market.layers.allSatisfy { $0.color == GraphLayer.black })
    }

    static func main() throws {
        precondition(TutorIntent("今天几号？香港什么天气？", continuing: false).permitsPublicOnlyRoute)
        for (text, continuing) in [("画出 y=x 的图像", false), ("只给提示：香港什么天气？", false),
                                   ("quiz me about the latest JUPAS deadline", false),
                                   ("把曲线平移到右边", true), ("在原文圈出最新截止日期", false)] {
            precondition(!TutorIntent(text, continuing: continuing).permitsPublicOnlyRoute, text)
        }
        for text in ["画供需曲线","按草稿画一个椭圆","plot y=x²","帮我把手绘的线拉直","draw a circle"] {
            precondition(TutorIntent(text,continuing:false).route == .graph)
        }
        for text in ["用荧光笔标出条件，钢笔圈出错行","画一张流程图","手写一遍","underline this"] {
            precondition(TutorIntent(text,continuing:false).route == .plan)
        }
        for text in ["不要画圆，解释一下","只给提示","Don't plot y=2x, just explain it","怎么画供需曲线"] {
            precondition(TutorIntent(text,continuing:true).route == .explain)
        }
        precondition(TutorIntent("右移两个单位",continuing:true).route == .graph)
        precondition(TutorIntent("解释画布里的供需曲线",continuing:false).route == .auto)
        for q in ["只給提示，怎麼畫圓？", "Only give me hints on how to draw it.", "Hints only, please."] {
            let hint = TutorIntent(q, continuing: true)
            precondition(hint.style == .hint && hint.route == .explain && !hint.interactive)
        }
        let stepped = TutorIntent("请为这题逐步板书", continuing: false)
        precondition(stepped.style == .boardSteps && stepped.route == .plan)
        let later = TutorIntent("帮我复习这章", continuing: false)
        precondition(later.style == .revision && later.interactive && later.route == .auto)
        precondition(TutorIntent("No hints, please. Plot y=x.", continuing: false).route == .graph)
        precondition(TutorIntent("Please grade my solution", continuing: false).style == .grade)
        precondition(TutorIntent("详细讲解这个概念", continuing: false).style == .detailed)
        precondition(TutorIntent("What is a quiz?", continuing: false).style == .automatic)
        for q in ["不要引导我思考，直接画出 y=x 的图像", "別引導我思考，直接畫出 y=x", "Don't ask me a guiding question; plot y=x."] {
            let explicit = TutorIntent(q, continuing: false)
            precondition(explicit.style == .automatic && explicit.route == .graph)
        }
        for q in ["不要逐步板书，直接告诉我答案", "請勿逐步板書，告訴我答案", "Skip the step-by-step on the board; tell me the result."] {
            let explicit = TutorIntent(q, continuing: false)
            precondition(explicit.style == .automatic && explicit.route == .auto)
        }
        precondition(!TutorIntent("Don't quiz me.", continuing: false).interactive)
        precondition(TutorIntent("不要只给提示，给我画图", continuing: false).route == .graph)
        precondition(TutorIntent.Route.auto.permits("plot_graph") && TutorIntent.Route.auto.permits("canvas_plan"))
        for route in [TutorIntent.Route.explain, .plan, .graph] {
            precondition(route.permits("inspect") && !route.permits("edit"))
        }
        precondition(!TutorIntent.Route.explain.permits("canvas_plan") && !TutorIntent.Route.explain.permits("sheet"))
        var step = TutorStep(action:.highlight,target:"pdf:12:4",box:[125,250,500,250])
        precondition(step.valid && step.rect(in:CGRect(x:1,y:2,width:800,height:200)) == CGRect(x:101,y:52,width:400,height:50))
        step.box = [881,0,120,30]
        precondition(!step.valid)
        step.box = []
        step.target = "row:0"
        precondition(!step.valid)
        let colored = try GraphProposal.read(#"{"series":[{"equation":"y=x^2","color":2}]}"#,base:MathGraph()).0
        precondition(colored.layers.first?.color == 2)
        try checkSketchIntentAndInk()
        try checkSketches()
        for prompt in ["画一条过原点的直线", "畫一條過原點的直線", "画1条过原点的直线", "a line through the origin"] {
            precondition(GraphRule.needsLineData(prompt))
        }
        for prompt in ["过原点，斜率为一", "过原点和 (2,3)", "a horizontal line through the origin"] {
            precondition(!GraphRule.needsLineData(prompt))
        }
        var graph = MathGraph()
        let size = CGSize(width: 640, height: 480)
        let view = GraphViewport(graph, size)
        func formula(_ s: String) -> GraphFunction {
            GraphFunction(GraphLayer(kind: .formula, text: s), graph)!
        }
        try checkSnapping()
        let exact: [(String, Double, Double)] = [
            ("−x²", 2, -4), ("(-x)^2", 2, 4), ("2^-2", 1, 0.25), ("2^3^2", 1, 512),
            ("sqrt(x+1)", 3, 2), ("√(x+1)", 3, 2), ("2x", 2, 4), ("sin(π/2)", 1, 1), ("cos(0)", 1, 1), ("ln(e)", 2, 1),
            ("log(100)", 2, 2), ("exp(0)", 0, 1), ("|x-1|", -1, 2), ("1/3", 0, 1 / 3), ("y=\\frac{x^{2}}{2}", 4, 8),
        ]
        for (s, x, y) in exact {
            guard let f = GraphFunction(GraphLayer(kind: .formula, text: s), graph), abs(f.eval(x) - y) < 1e-8 else {
                fatalError(s)
            }
        }
        for s in [
            "", "x+alert(1)", "1/0", "y=2+", "x=2=3",
            String(repeating: "(", count: 100) + "1" + String(repeating: ")", count: 100),
        ] {
            precondition((try? GraphRule(s)) == nil, s)
        }
        for inequality in ["y>=-100*x^2-10", "x<=100*y^2+10"] {
            let strips = formula(inequality).paths(view)
            precondition(strips.count == 1 && strips[0].count > 2)
        }
        for frame in [CGRect(x: 0, y: 0, width: 100, height: 800), CGRect(x: 0, y: 0, width: 1200, height: 90)] {
            let exported = GraphViewport(graph, graph.outputSize(frame))
            precondition(abs(exported.top - GraphViewport(graph, frame.size).top) < 1e-9)
        }
        let segment = GraphFunction(GraphLayer(kind: .segment, points: [.init(1, 1), .init(0, 0)]), graph)!
        let derivative = segment.derivativeLayer(StudyPolynomial(segment.rule.tree, segment.values, false)!)!
        precondition(derivative.includes(0.5) && !derivative.includes(-1) && !derivative.includes(2))
        let large = CGRect(x: 600, y: 20, width: 3000, height: 2000)
        let fitted = CGRect(x: 86, y: 100, width: 852, height: 568)
        for zoom: CGFloat in [1, 2] {
            let drag = GraphFrameDrag(frame: large, preview: fitted, scale: zoom)
            let shifted = drag.updated(CGSize(width: 10, height: -4), resizing: false)
            precondition(shifted == large.offsetBy(dx: 10 / zoom, dy: -4 / zoom))
            precondition(drag.displayed(shifted) == fitted.offsetBy(dx: 10, dy: -4))
            let bigger = drag.updated(CGSize(width: 426, height: 0), resizing: true)
            precondition(bigger == CGRect(x: 600, y: 20, width: 4500, height: 3000))
        }
        let anchor = CGPoint(x: 230, y: 301)
        for _ in 0..<20 {
            graph.navigate(size, anchor: anchor, to: anchor, factor: 1.7)
            graph.navigate(size, anchor: anchor, to: anchor, factor: 1 / 1.7)
        }
        precondition(graph.center.distance(.init(0, 0)) < 1e-8)
        let short = GraphLayer(kind: .segment, points: [.init(0.106, -1), .init(0.10600001, 2)])
        precondition(GraphFunction(short, graph)!.paths(view) == [short.points])
        let vertical = GraphLayer(kind: .line, points: [.init(2, 1), .init(2, 0)])
        let clipped = GraphFunction(vertical, graph)!.paths(view)[0]
        precondition(clipped == [.init(2, view.top), .init(2, view.bottom)])
        precondition(GraphPoint(2, 0.32).distance(toSegmentFrom: clipped[0], to: clipped[1]) < 1e-10)
        let line = formula("2x")
        let curve = GraphLayer(kind: .formula, text: "y=x²+k")
        graph.layers = [line.layer, curve]
        graph.reconcile()
        for (k, count) in [(0.0, 2), (0.99, 2), (1.0, 1), (2.0, 0)] {
            graph.parameters["k"]?.value = k
            let roots = formula(curve.text).crossings(line, view: view)
            precondition(roots.count == count)
            for p in roots { precondition(abs(p.x * p.x + k - p.y) < 1e-7 && abs(p.y - 2 * p.x) < 1e-7) }
        }
        precondition(formula("x=2").crossings(line, view: view) == [.init(2, 4)])
        precondition(formula("1/x").crossings(formula("0"), view: view).isEmpty)
        precondition(formula("(x²−1)/(x−1)").eval(1).isNaN)
        let branches = formula("1/(x-0.13)").paths(view)
        precondition(
            branches.count >= 2
                && branches.allSatisfy { path in path.allSatisfy { $0.x < 0.13 } || path.allSatisfy { $0.x > 0.13 } })
        precondition(formula("abs(x)").tangent(0) == nil)
        precondition(abs((formula("x^2").derivative(2) ?? 0) - 4) < 1e-5)
        precondition(formula("tan(pi/2+x)").eval(0).isNaN)
        for source in ["x²+y²=4", "x²/4+y²=1", "x²/4-y²=1", "x²+y²<=4"] {
            var edges = 0
            formula(source).contours(view) { pts, fill in if !fill { edges += max(0, pts.count - 1) } }
            precondition(edges > 5)
        }
        for relation in ["1/(x^2+y^2-1)=0", "0.00000001/(x^2+y^2-1)=0"] {
            var falseEdges = 0
            formula(relation).contours(view) { _, shaded in if !shaded { falseEdges += 1 } }
            precondition(falseEdges == 0)
        }
        for relation in ["(x-y-0.123)^2=0", "0=(x-y-0.123)^4", "abs(x-y-0.123)=0",
                         "(x-y-0.123)*(x-y-0.123)=0"] {
            var edgeCount = 0
            formula(relation).contours(view) { pts, _ in
                precondition(pts.allSatisfy { abs($0.x - $0.y - 0.123) < 0.00001 })
                edgeCount += pts.count
            }
            precondition(edgeCount > 50, relation)
        }
        precondition(formula("(x-y)^2>=0").rule.tree.value(0, 1) == 1)
        var realEdges = 0
        formula("(x^2+y^2-4)/(x^2+y^2-1)=0").contours(view) { points, _ in
            for p in points { precondition(abs(p.x*p.x+p.y*p.y-4)<0.0001) }
            realEdges += 1
        }
        precondition(realEdges > 50)
        let zero = formula("0")
        let touch = formula("(x-0.1)^4").crossings(zero, view: view)
        precondition(touch.count == 1 && abs(touch[0].x - 0.1) < 1e-7)
        precondition(formula("(x-0.1)^4+0.000001").crossings(zero, view: view).isEmpty)
        precondition(formula("100x²").derivative(0) == 0)
        let tiny = formula("(x-0.04)^2+(y-0.04)^2=0.0025")
        var outline = 0
        tiny.contours(GraphViewport(graph, CGSize(width: 600, height: 400))) { pts, fill in
            if !fill { outline += pts.count }
        }
        precondition(outline >= 8)
        for eq in ["x²+y²=9","x²+y²<=9","x²-y²>=1"] {
            let right = GraphLayer(kind: .formula, text: eq, lower: 0, upper: 3, openLeft: true)
            var count = 0
            GraphFunction(right,graph)!.contours(view) { pts, _ in
                precondition(pts.allSatisfy { $0.x > 0 && $0.x <= 3 })
                count += pts.count
            }
            precondition(count > 3)
        }
        let half = GraphLayer(kind: .formula, text: "x^2+y^2=9", lower: 0, upper: 3)
        let semicircle = GraphFunction(half, graph)!
        precondition(!semicircle.hitsContour(GraphPoint(-3, 0), in: view))
        precondition(semicircle.hitsContour(GraphPoint(3, 0), in: view))
        precondition(formula("y=100x").hitsContour(GraphPoint(0.1, 0), in: view))
        precondition(formula("x=100y").hitsContour(GraphPoint(0, 0.1), in: view))
        precondition(!formula("y=100x").hitsContour(GraphPoint(1, 0), in: view))
        precondition(!formula("y=1/x").hitsContour(GraphPoint(0, 0), in: view))
        var slider = MathGraph()
        slider.layers = [GraphLayer(kind: .formula, text: "y=k*x")]
        slider.parameters["k"] = GraphParameter(value: 1, min: 0, max: 2, step: 0.01)
        let echoed = try GraphProposal.read(slider.tutorPayload().text, base: slider).0
        precondition(slider == echoed)
        func moved(_ value: Int) throws -> GraphParameter {
            let response = #"{"series":[{"equation":"y=k*x"}],"values":{"k":\#(value)}}"#
            return try GraphProposal.read(response, base: slider).0.parameters["k"]!
        }
        let widened = try moved(-3)
        precondition(widened == GraphParameter(value: -3, min: -3, max: 2, step: 0.01))
        let largeValue = try moved(99_999_999)
        precondition(largeValue.valid && largeValue.max == 99_999_999 && largeValue.min == 0)
        precondition((try? moved(100_000_001)) == nil)
        var crowded = MathGraph()
        for i in 0..<12 {
            let points = (0..<128).map { GraphPoint(Double($0) / 5, Double(i)) }
            crowded.layers.append(GraphLayer(kind: .spline, points: points))
        }
        let payload = crowded.tutorPayload()
        precondition(payload.text.utf16.count <= 5400 && !payload.retained.isEmpty)
        let roundTrip = try GraphProposal.read(payload.text, base: crowded).0
        precondition(roundTrip.layers == crowded.layers)
        let square = StudyPolynomial(formula("x²").rule.tree, [:], false)!
        precondition(square.derivative == "2x" && square.integral(0, 1) == "= 1/3")
        precondition(StudyPolynomial(formula("x^3").rule.tree, [:], false)!.extrema.isEmpty)
        precondition(StudyPolynomial(formula("x^3-3x").rule.tree, [:], false)!.extrema.count == 2)
        precondition(StudyPolynomial(formula("1/x").rule.tree, [:], false) == nil)
        var triangle = GraphTriangle.make(MathGraph())
        var geometry = graph
        geometry.layers = [triangle]
        geometry.reconcile()
        let shape = #"{"series":[{"kind":"spline","points":[[-2,-1.5],[2,-1.5],[-2,1.5]]},{"equation":"x^2"}]}"#
        let copied = try GraphProposal.read(shape, base: geometry).0
        precondition(GraphTriangle(copied.layers[0])?.area == 6 && copied.layers[0].id == triangle.id)
        let explicit = #"{"series":[{"kind":"spline","points":[[0,0],[4,0],[0,3]],"triangle":true}]}"#
        let restoredTriangle = try GraphProposal.read(explicit, base: graph).0
        precondition(GraphTriangle(restoredTriangle.layers[0])?.area == 6)
        let invalidTriangle = #"{"series":[{"kind":"spline","points":[[0,0],[4,0]],"triangle":true}]}"#
        precondition((try? GraphProposal.read(invalidTriangle, base: graph)) == nil)
        let tri = GraphTriangle(triangle)!
        precondition(tri.area == 6 && tri.lengths.reduce(0,+) == 12 && tri.angles[0] == 90)
        triangle.points[2] = tri.midpoints[0]
        precondition(GraphTriangle(triangle)!.flat)
        let market = MathGraph.market
        let taxed = GraphMarket(market, tax: 1.2)!
        precondition(abs(taxed.quantity-4) < 1e-8 && abs(taxed.buyer-5.6) < 1e-8 && abs(taxed.seller-4.4) < 1e-8)
        precondition([taxed.consumer,taxed.producer,taxed.revenue].allSatisfy { abs($0-4.8) < 1e-8 })
        precondition(abs(taxed.loss-0.6) < 1e-8 && GraphMarket(market, tax: 6) == nil)
        let eq = GraphFunction(market.layers[0], market)!.crossings(GraphFunction(market.layers[1], market)!, view: view)
        precondition(eq.count == 1 && eq[0].distance(.init(5, 5)) < 1e-8)
        let sample =
            #"{"axes":["Q","P"],"ticks":[1,2],"series":[{"equation":"P=8-Q","name":"D"},{"kind":"line","points":[[0,0],[1,1]],"name":"S"}]}"#
        let (draft, _) = try GraphProposal.read(sample, base: graph)
        precondition(draft.valid && draft.guides && draft.tickY == 2)
        let wrong = GraphProposal.Claim(kind:"equilibrium",first:0,second:1,x:4,value:5)
        precondition(wrong.verify(market).contains("(5, 5)"))
        let restored = try JSONDecoder().decode(MathGraph.self, from: JSONEncoder().encode(graph))
        precondition(restored == graph && restored.valid)
        for s in [
            #"{"series":[{"equation":"eval(x)"}]}"#, #"{"series":[{"kind":"point","points":[[0]]}]}"#,
            sample.replacingOccurrences(of: "[1,2]", with: "[-1,0]"),
        ] {
            precondition((try? GraphProposal.read(s, base: graph)) == nil)
        }
        let sketch = GraphLayer(kind: .sketch, points: (0..<80).map { GraphPoint(Double($0), sin(Double($0) / 6)) })
        let open = #"{"series":[{"equation":"y=x","minX":0,"maxX":1,"openLeft":true,"openRight":true}]}"#
        let kept = try GraphProposal.read(open, base: graph).0
        let oldFormat = #"{"series":[{"equation":"y=x","minX":0,"maxX":1}]}"#
        let inherited = try GraphProposal.read(oldFormat, base: kept).0
        for item in [kept.layers[0], inherited.layers[0]] {
            precondition(!item.includes(0) && item.includes(0.5) && !item.includes(1))
        }
        var original = MathGraph()
        original.layers = [sketch, GraphLayer(kind: .formula, text: "x", hidden: true)]
        var offline = original
        offline.layers.append(GraphLayer(kind: .formula, text: "x^2"))
        let accepted = offline.preservingDrafts(from: original)
        precondition(accepted.valid && accepted.layers == offline.layers)
        precondition(kept.preservingDrafts(from: original).layers.count == 3)
        let smooth = sketch.smoothed(tolerance: 0.1)!
        precondition(smooth.valid && smooth.kind == .spline && smooth.points.count < sketch.points.count)
        precondition(smooth.points.first == sketch.points.first && smooth.points.last == sketch.points.last)
        let archive = try GraphArchive(graph)
        let encoded = try PropertyListEncoder().encode(archive)
        let decoded = try PropertyListDecoder().decode(GraphArchive.self, from: encoded)
        precondition(decoded.graph == graph && decoded.raw == archive.raw)
        precondition((try? GraphRule("x2")) == nil)
        print("Graph checks passed")
    }
}
