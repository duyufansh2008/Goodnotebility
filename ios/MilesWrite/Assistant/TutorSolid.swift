import SwiftUI
import simd

/// Editable, bounded wireframe. The 2D projection remains usable in exports
/// and by older clients that don't know about the optional solid model.
struct TutorSolid: Codable, Equatable {
    var vertices: [[Double]]
    var edges: [[Int]]
    var labels: [String]?
    var section: [Int]?
    var yaw: Double?
    var pitch: Double?

    var valid: Bool {
        guard (3...32).contains(vertices.count), (1...64).contains(edges.count),
              vertices.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) < 1e6 } }),
              edges.allSatisfy({ $0.count == 2 && $0[0] != $0[1] && $0.allSatisfy(vertices.indices.contains) }),
              (yaw ?? 0).isFinite, (pitch ?? 0).isFinite,
              (labels?.count ?? 0) <= vertices.count, labels?.allSatisfy({ $0.count <= 8 }) != false
        else { return false }
        if let section, !section.isEmpty {
            guard (3...16).contains(section.count), Set(section).count == section.count,
                  section.allSatisfy(vertices.indices.contains) else { return false }
            let p = section.map { vertex($0) }
            let normal = simd_cross(p[1]-p[0],p[2]-p[0])
            guard simd_length(normal) > 1e-8, p.allSatisfy({
                abs(simd_dot($0-p[0],simd_normalize(normal))) < 1e-5
            }) else { return false }
        }
        return true
    }

    private func vertex(_ i:Int) -> SIMD3<Double> {
        SIMD3(vertices[i][0],vertices[i][1],vertices[i][2])
    }

    func projected() throws -> TutorDiagram {
        guard valid else { throw TutorError() }
        let a = yaw ?? -0.56, b = pitch ?? 0.37
        let raw = vertices.indices.map { i -> SIMD3<Double> in
            let v = vertex(i)
            let z = v.x*sin(a)+v.z*cos(a)
            return SIMD3(v.x*cos(a)-v.z*sin(a), -v.y*cos(b)+z*sin(b), v.y*sin(b)+z*cos(b))
        }
        let low = raw.reduce(raw[0]) { simd_min($0,$1) }
        let high = raw.reduce(raw[0]) { simd_max($0,$1) }
        let span = high-low, center = (low+high)/2
        guard max(span.x,span.y) > 1e-8 else { throw TutorError() }
        let k = min(520/max(0.00001,span.x),310/max(0.00001,span.y))
        let points = raw.map { [320+($0.x-center.x)*k,200+($0.y-center.y)*k] }
        var diagram = TutorDiagram()
        for e in edges {
            let near = (raw[e[0]].z+raw[e[1]].z)/2 >= center.z
            diagram.lines.append(.init(color:near ? "#125B75" : "#86A8BD", points:[points[e[0]],points[e[1]]]))
        }
        if var ring = section, let first = ring.first {
            ring.append(first)
            diagram.lines.append(.init(color:"#D44340",points:ring.map { points[$0] }))
        }
        for (i,label) in (labels ?? []).enumerated() where !label.isEmpty {
            diagram.labels.append(.init(x:points[i][0]+4,y:points[i][1]-10,text:label))
        }
        diagram.solid = self
        guard diagram.valid else { throw TutorError() }
        return diagram
    }
}

struct TutorSolidEditor: View {
    let original: TutorSolid
    let save: (BoardBlock) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rotation = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var error = ""

    private var model: TutorSolid {
        var value = original
        value.yaw = (original.yaw ?? -0.56) + Double(rotation.width + drag.width) / 120
        value.pitch = (original.pitch ?? 0.37) + Double(rotation.height + drag.height) / 120
        return value
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let diagram = try? model.projected() {
                    DiagramLayer(diagram: diagram)
                        .aspectRatio(1.6,contentMode:.fit)
                        .contentShape(Rectangle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in
                            state = value.translation
                        }.onEnded { value in
                            rotation.width += value.translation.width
                            rotation.height += value.translation.height
                        })
                }
                HStack {
                    Button { rotation.width -= 35 } label: { Image(systemName:"arrow.left") }
                        .accessibilityLabel(Text("向左旋转",tableName:"Assistant"))
                    Button { rotation.width += 35 } label: { Image(systemName:"arrow.right") }
                        .accessibilityLabel(Text("向右旋转",tableName:"Assistant"))
                    Button { rotation.height -= 35 } label: { Image(systemName:"arrow.up") }
                        .accessibilityLabel(Text("向上旋转",tableName:"Assistant"))
                    Button { rotation.height += 35 } label: { Image(systemName:"arrow.down") }
                        .accessibilityLabel(Text("向下旋转",tableName:"Assistant"))
                }.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
                if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red) }
            }
            .padding().navigationTitle(Text("旋转立体图",tableName:"Assistant"))
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        do { try save(TutorPlot.block(model.projected())); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}
