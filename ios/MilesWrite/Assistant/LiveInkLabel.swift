import SwiftUI
import UIKit

struct LivePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.65 : 1)
            .animation(reduceMotion ? nil : .smooth(duration:0.15),value:configuration.isPressed)
    }
}

extension View {
    func liveQuestion() -> some View {
        self.padding(.horizontal,16).padding(.vertical,11)
            .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:21,style:.continuous))
            .padding(.leading,38).transition(.opacity.combined(with:.move(edge:.bottom)))
    }
}

/// Tint just the arriving glyph runs. The mask is composited by Core
/// Animation and removed on completion. No frame-by-frame text layout.
final class LiveInkLabel: UILabel {
    private var arriving: NSRange?
    private var revision = 0
    func display(_ rendered:NSAttributedString,animate:Bool) {
        let old = attributedText?.string ?? ""
        revision += 1
        layer.mask = nil
        arriving = nil
        if animate && !UIAccessibility.isReduceMotionEnabled && rendered.length > 0 {
            let start = rendered.string.hasPrefix(old) ? old.utf16.count : 0
            let i = max(start,rendered.length-64)
            if i < rendered.length { arriving = NSRange(location:i,length:rendered.length-i) }
        }
        attributedText = rendered
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let arriving, let text = attributedText, bounds.width > 0, bounds.height > 0 else { return }
        self.arriving = nil
        let current = revision
        let manager = NSLayoutManager()
        let box = NSTextContainer(size:CGSize(width:bounds.width,height:.greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        manager.addTextContainer(box)
        let storage = NSTextStorage(attributedString:text)
        storage.addLayoutManager(manager)
        let glyphs = manager.glyphRange(forCharacterRange:arriving,actualCharacterRange:nil)
        let mask = CALayer()
        mask.frame = bounds
        let path = UIBezierPath(rect:bounds)
        let stable = CAShapeLayer()
        stable.fillRule = .evenOdd
        stable.fillColor = UIColor.black.cgColor
        mask.addSublayer(stable)
        var regions = [CGRect]()
        manager.enumerateLineFragments(forGlyphRange:glyphs) { _,_,_,range,_ in
            let portion = NSIntersectionRange(range,glyphs)
            guard portion.length > 0 else { return }
            let rect = manager.boundingRect(forGlyphRange:portion,in:box).intersection(self.bounds)
            if !rect.isEmpty { regions.append(rect) }
        }
        guard !regions.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                if let self, self.revision == current { self.layer.mask = nil }
            }
        }
        for (index,rect) in regions.enumerated() {
            path.append(UIBezierPath(rect:rect))
            let fade = CAGradientLayer()
            fade.frame = rect
            fade.startPoint = .zero
            fade.endPoint = CGPoint(x:1,y:0)
            fade.colors = [UIColor.black.cgColor,UIColor.black.cgColor,UIColor.black.withAlphaComponent(0.23).cgColor]
            fade.locations = [0,1,1]
            let animation = CABasicAnimation(keyPath:"locations")
            animation.fromValue = [0.0,0.0,0.34]
            animation.toValue = [0.0,1.0,1.0]
            animation.duration = 0.24
            animation.fillMode = .backwards
            animation.beginTime = CACurrentMediaTime()+min(0.18,Double(index)*0.05)
            fade.add(animation,forKey:"ink")
            mask.addSublayer(fade)
        }
        stable.path = path.cgPath
        layer.mask = mask
        CATransaction.commit()
    }
}
