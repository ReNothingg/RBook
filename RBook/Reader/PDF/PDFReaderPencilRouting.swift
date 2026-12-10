import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

protocol PDFReaderCanvasRouting: AnyObject {
    func canvasShouldReceive(_ event: UIEvent?, at point: CGPoint, in canvas: PDFReaderCanvasView) -> Bool
}

final class PDFReaderCanvasView: PKCanvasView {
    weak var router: (any PDFReaderCanvasRouting)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let router, !router.canvasShouldReceive(event, at: point, in: self) { return nil }
        return super.hitTest(point, with: event)
    }
}

final class PDFReaderPencilProbe: UIGestureRecognizer {
    var onPencilTouch: ((UITouch) -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches where touch.type == .pencil {
            onPencilTouch?(touch)
        }
        state = .failed
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

final class PDFReaderPencilTracker {
    private(set) var isHovering = false
    private var hoverLocation: CGPoint?
    private var hoverEndedAt: CFTimeInterval = -1_000
    private var fallbackUntil: CFTimeInterval = -1_000

    private static let proximity: CGFloat = 120
    private static let hoverGrace: CFTimeInterval = 0.45
    private static let fallbackWindow: CFTimeInterval = 4

    func hoverMoved(isPencilSample: Bool, location: CGPoint) {
        guard location.x.isFinite, location.y.isFinite else { return }
        if isPencilSample {
            isHovering = true
            hoverLocation = location
        } else if isHovering {
            hoverLocation = location
        }
    }

    func hoverEnded() {
        guard isHovering else { return }
        isHovering = false
        hoverEndedAt = CACurrentMediaTime()
    }

    func isPencilLikely(at point: CGPoint) -> Bool {
        let now = CACurrentMediaTime()
        if now < fallbackUntil { return true }
        guard let hoverLocation, isNear(point, hoverLocation) else { return false }
        return isHovering || now - hoverEndedAt <= Self.hoverGrace
    }

    func isPencilHovering(near point: CGPoint) -> Bool {
        guard isHovering else { return false }
        guard let hoverLocation else { return true }
        return isNear(point, hoverLocation, factor: 3)
    }

    func pencilTouchBegan(routedToCanvas: Bool, couldDraw: Bool) {
        let now = CACurrentMediaTime()
        if !routedToCanvas && couldDraw {
            fallbackUntil = now + Self.fallbackWindow
        } else if fallbackUntil > now {
            fallbackUntil = now + Self.fallbackWindow
        }
    }

    func reset() {
        isHovering = false
        hoverLocation = nil
        hoverEndedAt = -1_000
        fallbackUntil = -1_000
    }

    private func isNear(_ a: CGPoint, _ b: CGPoint, factor: CGFloat = 1) -> Bool {
        let dx = a.x - b.x
        let dy = a.y - b.y
        let limit = Self.proximity * factor
        return dx * dx + dy * dy <= limit * limit
    }
}

final class PDFReaderTouchTypePolicy {
    private let originals = NSMapTable<UIGestureRecognizer, NSArray>.weakToStrongObjects()
    private static let pencilRaw = UITouch.TouchType.pencil.rawValue

    func setPencilExcluded(_ excluded: Bool, for recognizer: UIGestureRecognizer) {
        if excluded {
            let current = recognizer.allowedTouchTypes
            guard current.contains(where: { $0.intValue == Self.pencilRaw }) else { return }
            if originals.object(forKey: recognizer) == nil {
                originals.setObject(current as NSArray, forKey: recognizer)
            }
            recognizer.allowedTouchTypes = current.filter { $0.intValue != Self.pencilRaw }
        } else if let original = originals.object(forKey: recognizer) as? [NSNumber] {
            originals.removeObject(forKey: recognizer)
            recognizer.allowedTouchTypes = original
        }
    }
}
