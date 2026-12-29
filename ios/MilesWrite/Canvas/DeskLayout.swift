import SwiftUI

struct DeskIcon: View {
    let name: String
    let size: CGFloat
    init(_ name: String, size: CGFloat = 24) {
        self.name = name
        self.size = size
    }
    var body: some View {
        Image("desk-" + name).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct ToolbarGlyph: View {
    let name: String
    var active = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            switch name {
            case "settings": Image(systemName: "gearshape").font(.system(size: 22))
            case "file": Image(systemName: "folder.badge.plus").font(.system(size: 21))
            default: Image("toolbar-" + name).renderingMode(.template).resizable().scaledToFit()
            }
        }
            .foregroundStyle(active && name != "select" ? Color(uiColor: .link) :
                (scheme == .dark ? Color(white: 0.92) : Color(red: 0.27, green: 0.31, blue: 0.38)))
            .background {
                if name == "select" && active {
                    Image("toolbar-hand-fill").renderingMode(.template).resizable()
                        .foregroundStyle(.indigo.opacity(0.32))
                }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
    }
}

extension View {
    func edgeLight<S: InsettableShape>(_ shape: S) -> some View {
        overlay {
            shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.20), .white.opacity(0.68)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 6)
                .blur(radius: 4).clipShape(shape).allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.11), .white.opacity(0.93)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.25).allowsHitTesting(false))
    }

    @ViewBuilder func deskGlass(radius: CGFloat) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(.indigo.opacity(0.045)), in: outline).edgeLight(outline)
        } else {
            background(.regularMaterial, in: outline)
                .overlay(outline.stroke(.white.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.09), radius: 5, y: 4)
        }
    }
}

enum ToolbarEdge: String, CaseIterable {
    case top, right, bottom, left
    var horizontal: Bool { self == .top || self == .bottom }
    var name: LocalizedStringKey {
        switch self {
        case .top: "顶部"
        case .bottom: "底部"
        case .left: "左侧"
        case .right: "右侧"
        }
    }
}

/// All controls and flyouts use the same unobscured rectangle in window coordinates.
struct DeskLayout {
    // Two 44 pt history actions, four points of padding, a 6 pt gap
    // and the separate 44 pt thumbnail button.
    private static let pageActionsWidth: CGFloat = 142
    let safe: CGRect
    let work: CGRect
    let dock: CGRect
    let navigation: CGRect
    let boardPickerWidth: CGFloat
    let focusButtonWidth: CGFloat
    let edge: ToolbarEdge
    let step: CGFloat
    let quickInkCount: Int
    let scrolls: Bool

    init(size: CGSize, insets: EdgeInsets, edge: ToolbarEdge = .right, paged: Bool = false, focused: Bool = false) {
        let left = max(14, insets.leading), top = max(12, insets.top)
        let width = max(1, size.width - left - max(14, insets.trailing))
        let height = max(1, size.height - top - max(12, insets.bottom))
        self.init(safe: CGRect(x: left, y: top, width: width, height: height), edge: edge, paged: paged, focused: focused)
    }

    init(safe: CGRect, edge: ToolbarEdge, paged: Bool, focused: Bool) {
        self.safe = safe
        self.edge = edge
        // Keep the same title anchor across all four edges. Spend spare width
        // on the title only after reserving a full row for the original tools.
        let fixedSlots = CGFloat(Instrument.allCases.count + 7)
        let minimumDock = 52 + fixedSlots * 44
        let navigationWidth = max(1, safe.width - 66)
        focusButtonWidth = navigationWidth >= 470 ? 142 : 44
        let focusSpace = focused ? focusButtonWidth + 8 : 0
        let compactTitle: CGFloat = paged && !focused
            ? (navigationWidth >= 300 ? min(112, navigationWidth - 52 - Self.pageActionsWidth - 8) : 44)
            : max(44, min(168, navigationWidth - 52 - focusSpace))
        let spare = safe.width - 52 - focusSpace - 10 - minimumDock
        boardPickerWidth = max(compactTitle, min(252, spare))
        navigation = CGRect(origin: safe.origin, size: CGSize(width: 52 + boardPickerWidth + focusSpace, height: 48))

        // Give the dock, not the navigation, responsibility for avoiding the corner.
        // In narrow windows keep a usable scroll lane rather than squeezing tools out.
        var lane = safe
        if edge == .left {
            lane.origin.y = navigation.maxY + 10
            lane.size.height = max(1, safe.maxY - lane.minY)
        } else if edge == .top {
            let start = navigation.maxX + 10
            if safe.maxX - start >= 52 + 3 * 44 {
                lane.origin.x = start
                lane.size.width = safe.maxX - start
            } else {
                lane.origin.y = navigation.maxY + 10
                lane.size.height = max(1, safe.maxY - lane.minY)
            }
        }
        let length = edge.horizontal ? lane.width : lane.height
        // Never hide another tool to make room for a shortcut. Keep the
        // geometry stable when switching tools, including the eraser.
        let extra = length - minimumDock
        quickInkCount = extra >= 3 * 44 ? 3 : (extra >= 2 * 44 ? 2 : (extra >= 44 ? 1 : 0))
        let slots = fixedSlots + CGFloat(quickInkCount)
        // Reserve 44 pt for the fixed drag handle and 4 pt at either end.
        step = min(48, max(44, (length - 52) / slots))
        let full = slots * step + 52
        scrolls = full > length + 0.01
        let visible = min(full, length)
        if edge.horizontal {
            dock = CGRect(x: max(lane.minX, safe.midX - visible / 2), y: edge == .top ? lane.minY : safe.maxY - 56,
                          width: visible, height: 56)
        } else {
            dock = CGRect(x: edge == .left ? safe.minX : safe.maxX - 56, y: max(lane.minY, safe.midY - visible / 2),
                          width: 56, height: visible)
        }
        let workTop = edge == .top ? dock.maxY + 10 : safe.minY
        work = CGRect(x: safe.minX + (edge == .left ? 66 : 0), y: workTop,
                      width: max(1, safe.width - (edge.horizontal ? 0 : 66)),
                      height: max(1, safe.maxY - (edge == .bottom ? 66 : 0) - workTop))
    }

    func nearest(to p: CGPoint) -> ToolbarEdge {
        let distances: [(ToolbarEdge, CGFloat)] = [
            (.left, p.x - safe.minX), (.right, safe.maxX - p.x),
            (.top, p.y - safe.minY), (.bottom, safe.maxY - p.y)
        ]
        return distances.min { $0.1 < $1.1 }?.0 ?? edge
    }

    var pageActions: CGRect {
        CGRect(x: work.maxX - Self.pageActionsWidth, y: work.minY + (workWidth < 248 ? 52 : 0),
               width: Self.pageActionsWidth, height: 48)
    }

    var pageStepper: CGRect {
        // Both arrows are 44 pt and the current / total button is 50 pt high.
        CGRect(x: work.minX, y: max(work.minY, work.maxY - 138), width: 44, height: 138)
    }

    var workWidth: CGFloat { work.width }
    var workCenter: CGFloat { work.midX }
    var panelWidth: CGFloat { min(256, work.width) }
    var compactHistory: Bool { work.width < 296 }
    var historySpace: CGFloat { compactHistory ? 100 : 144 }
    var footerWidth: CGFloat { min(288, max(1, work.width - historySpace)) }
    var footerCenter: CGFloat {
        min(work.maxX - footerWidth / 2, max(safe.midX, work.minX + historySpace + footerWidth / 2))
    }
    func panelOrigin(width: CGFloat, slot: Int) -> CGPoint {
        let offset = 48 + CGFloat(slot) * step
        if edge.horizontal {
            let x = min(work.maxX - width, max(work.minX, dock.minX + offset + (step - width) / 2))
            return CGPoint(x: x, y: edge == .top ? work.minY : work.maxY)
        }
        let x = edge == .left ? work.minX : work.maxX - width
        let y = min(dock.minY + min(145, max(0, offset - 18)), max(work.minY, work.maxY - 280))
        // A tall brush palette on a short window must not cover the pinned buttons either.
        let sharesCorner = x < navigation.maxX && x + width > navigation.minX
        return CGPoint(x: x, y: sharesCorner ? max(navigation.maxY + 10, y) : y)
    }
}

extension WritingDesk {
    func icon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium))
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(width: 44, height: 44)
            .background(selected ? accent : Color.clear, in: Circle())
            .contentShape(Rectangle())
    }
}

extension View {
    @ViewBuilder func deskMaterial() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(.indigo.opacity(0.055)), in: .capsule).edgeLight(Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
