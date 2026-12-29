import PencilKit
import SwiftUI

/// Temporary visuals are siblings of the board surfaces, never members of
/// the ink drawing, object list, screenshot or PDF export.
@MainActor final class TutorWritingPlayback {
    private var overlay: UIView?
    private var pointer: UIView?

    func point(at target:CGRect,on board:CanvasController) {
        pointer?.removeFromSuperview()
        let visible = board.visible
        let z = board.canvas.zoomScale
        let box = CGRect(x:(target.minX-visible.minX)*z,y:(target.minY-visible.minY)*z,
                         width:target.width*z,height:target.height*z)
        let ring = UIView(frame:box.insetBy(dx:-4,dy:-3))
        ring.layer.cornerRadius = 6
        ring.layer.borderWidth = 2
        ring.layer.borderColor = UIColor.systemTeal.cgColor
        ring.backgroundColor = UIColor.systemTeal.withAlphaComponent(0.09)
        ring.isUserInteractionEnabled = false
        ring.accessibilityElementsHidden = true
        board.view.addSubview(ring)
        pointer = ring
    }
    private var previews = [UIViewController]()

    private var pauseStart: CFTimeInterval?
    private var pauseDuration = 0.0
    var time: CFTimeInterval { (pauseStart ?? CACurrentMediaTime()) - pauseDuration }

    func setPaused(_ paused: Bool) {
        let now = CACurrentMediaTime()
        if paused, pauseStart == nil {
            pauseStart = now
            if let layer = overlay?.layer {
                let local = layer.convertTime(now,from:nil)
                layer.speed = 0
                layer.timeOffset = local
            }
        } else if !paused, let start = pauseStart {
            pauseDuration += now-start
            pauseStart = nil
            if let layer = overlay?.layer {
                let offset = layer.timeOffset
                layer.speed = 1
                layer.timeOffset = 0
                layer.beginTime = 0
                layer.beginTime = layer.convertTime(now,from:nil)-offset
            }
        }
    }

    func clear() {
        pointer?.removeFromSuperview()
        pointer = nil
        overlay?.layer.removeAllAnimations()
        overlay?.removeFromSuperview()
        overlay = nil
        previews.removeAll()
    }

    private func wait(_ seconds:Double) async throws {
        let end = time + seconds
        while pauseStart != nil || time < end {
            try await Task.sleep(for:.seconds(pauseStart == nil ? max(0.001,end-time) : 0.05))
        }
        try Task.checkCancellation()
    }

    private func focus(_ target:CGRect, in board:CanvasController, work:CGRect, fast:Bool) async throws {
        let available = work.isEmpty ? board.view.bounds : work
        let safe = available.insetBy(dx:22,dy:min(82,available.height*0.2))
        guard safe.width > 0, safe.height > 0 else { throw TutorError() }
        let z = board.canvas.zoomScale
        let current = board.visible
        let projected = CGRect(x:(target.minX-current.minX)*z,y:(target.minY-current.minY)*z,
                               width:target.width*z,height:target.height*z)
        let fit = min(safe.width/max(1,target.width),safe.height/max(1,target.height))
        let preferred = fast ? z : max(z,1.05)
        let scale = max(board.canvas.minimumZoomScale,min(preferred,fit))
        // At normal speed follow the next question even when it just fits
        // at the bottom of the viewport. Keep the column stable if possible.
        let follow = !fast && pointer == nil && abs(projected.midY-safe.midY) > min(95,safe.height*0.15)
        guard follow || !safe.contains(projected) || scale > z+0.1 else { return }
        let from = board.boardCenter
        let keepColumn = abs(z-scale) < 0.001 && projected.minX >= safe.minX && projected.maxX <= safe.maxX
        let to = CGPoint(x:keepColumn ? from.x : target.midX+(board.view.bounds.midX-safe.midX)/scale,
                         y:target.midY+(board.view.bounds.midY-safe.midY)/scale)
        let travel = hypot(to.x-from.x,to.y-from.y)*scale
        try await LivePan.move(board, to:to, scale:scale, instant:fast, distance:travel, clock:self)
        if !fast { try await wait(0.04) }
    }

    func play(_ edit:TutorWritingEdit, on board:CanvasController, work:CGRect, rate:Double,
              validity: @MainActor () throws -> Void) async throws {
        let reduced = UIAccessibility.isReduceMotionEnabled
        let fast = rate >= 3 || reduced
        try await wait(0)
        try await focus(edit.bounds,in:board,work:work,fast:fast)
        try await wait(0)
        try validity()
        clear()
        let view = UIView(frame:board.view.bounds)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.clipsToBounds = true
        board.view.addSubview(view)
        overlay = view
        let origin = board.visible.origin
        let z = board.canvas.zoomScale
        let map = CGAffineTransform(scaleX:z,y:z).translatedBy(x:-origin.x,y:-origin.y)
        let tip = CAShapeLayer()
        tip.path = UIBezierPath(ovalIn:CGRect(x:-4.5,y:-4.5,width:9,height:9)).cgPath
        tip.fillColor = UIColor.white.cgColor
        tip.strokeColor = UIColor.systemTeal.cgColor
        tip.lineWidth = 2
        tip.shadowColor = UIColor.systemTeal.cgColor
        tip.shadowRadius = 7
        tip.shadowOpacity = 0.8
        tip.zPosition = 10
        tip.isHidden = true
        view.layer.addSublayer(tip)
        // Lift between marks. Animate the tip without drawing a line from
        // a pencilled letter to its option or to the explanation.
        func travel(to point:CGPoint) async throws {
            guard !fast else { return }
            let from = tip.position
            let distance = hypot(point.x-from.x,point.y-from.y)
            guard !tip.isHidden, distance > 24 else { return }
            let move = CABasicAnimation(keyPath:"position")
            move.fromValue = from
            move.toValue = point
            move.duration = min(0.32,0.09+Double(distance)/2100)/rate
            move.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tip.position = point
            tip.add(move,forKey:"lift")
            CATransaction.commit()
            try await wait(move.duration)
            try validity()
        }
        for stroke in edit.ink {
            try validity()
            let path = UIBezierPath()
            var distance: CGFloat = 0
            var prior:CGPoint?
            for point in stroke.path {
                let p = point.location.applying(stroke.transform).applying(map)
                if let prior {
                    distance += hypot(p.x-prior.x,p.y-prior.y)
                    path.addLine(to:p)
                } else { path.move(to:p) }
                prior = p
            }
            if let start = stroke.path.first {
                try await travel(to:start.location.applying(stroke.transform).applying(map))
            }
            let shape = CAShapeLayer()
            shape.path = path.cgPath
            shape.strokeColor = stroke.ink.color.cgColor
            shape.opacity = stroke.ink.inkType == .marker ? Float(stroke.path.first?.opacity ?? 1) * 0.4 : 1
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.lineWidth = max(1,(stroke.path.first?.size.width ?? 2)*z)
            view.layer.addSublayer(shape)
            if !fast {
                let seconds = min(0.42,max(0.065,Double(distance/z)/220))/rate * min(1,16/Double(max(1,edit.ink.count)))
                let draw = CABasicAnimation(keyPath:"strokeEnd")
                draw.fromValue = 0
                draw.toValue = 1
                draw.duration = seconds
                let move = CAKeyframeAnimation(keyPath:"position")
                move.path = path.cgPath
                move.calculationMode = .paced
                move.duration = seconds
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                tip.position = path.currentPoint
                tip.isHidden = false
                tip.add(move,forKey:"write")
                shape.add(draw,forKey:"stroke")
                CATransaction.commit()
                try await wait(seconds)
            }
        }
        for block in edit.blocks {
            try validity()
            try await travel(to:CGPoint(x:block.frame.minX+8,y:block.frame.minY+12).applying(map))
            tip.isHidden = true
            let host = UIHostingController(rootView:BlockLayer(item:block,selected:false))
            host.view.backgroundColor = .clear
            host.view.bounds = CGRect(origin:.zero,size:block.frame.size)
            host.view.center = CGPoint(x:block.frame.midX,y:block.frame.midY).applying(map)
            host.view.transform = CGAffineTransform(scaleX:z,y:z)
            previews.append(host)
            view.addSubview(host.view)
            host.view.layoutIfNeeded()
            if !fast {
                let rows = block.kind == .sheet ? max(1,block.rows.count) :
                    (block.kind == .text ? max(1,Int((block.frame.height-10)/(block.size*1.3))) : 1)
                let seconds = min(1.45,0.38+Double(rows-1)*0.15)/rate
                let mask = CAGradientLayer()
                mask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
                mask.locations = [0,0.86,1]
                mask.startPoint = .zero
                mask.endPoint = rows == 1 ? CGPoint(x:1,y:0) : CGPoint(x:0,y:1)
                mask.anchorPoint = .zero
                mask.position = .zero
                mask.bounds = CGRect(x:0,y:0,width:block.frame.width*1.18,height:block.frame.height*1.18)
                host.view.layer.mask = mask
                let reveal = CABasicAnimation(keyPath:rows == 1 ? "bounds.size.width":"bounds.size.height")
                reveal.fromValue = 0
                reveal.toValue = (rows == 1 ? block.frame.width:block.frame.height)*1.18
                reveal.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
                reveal.duration = seconds
                mask.add(reveal,forKey:"show")
                try await wait(seconds)
            }
        }
        try await wait(fast ? 0.09:0.22/rate)
        try validity()
    }
}
