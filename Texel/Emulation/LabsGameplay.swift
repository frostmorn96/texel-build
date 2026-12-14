import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// What Texel Labs changes on the game screen: the status bar (shown when that lab is on) and touch circles.
struct LabsGameplayChrome: ViewModifier {
    @State private var showsTouches = TexelLabs.isOn(.showTouches)
    @State private var showsStatusBar = TexelLabs.isOn(.statusBar)

    func body(content: Content) -> some View {
        content
            .overlay {
                if showsTouches {
                    ShowTouchesOverlay()
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                }
            }
            .statusBarHidden(!showsStatusBar)
    }
}

/// Draws a circle under each finger. It watches the window's touches with a recognizer that never claims them, so
/// the touch controls underneath get every touch exactly as before.
struct ShowTouchesOverlay: UIViewRepresentable {
    func makeUIView(context: Context) -> TouchCirclesView { TouchCirclesView() }
    func updateUIView(_ view: TouchCirclesView, context: Context) {}
}

final class TouchCirclesView: UIView {
    private var circles: [ObjectIdentifier: CAShapeLayer] = [:]
    private var observer: TouchObserver?
    private let diameter: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let observer { observer.view?.removeGestureRecognizer(observer) }
        observer = nil
        circles.values.forEach { $0.removeFromSuperlayer() }
        circles.removeAll()
        guard let window else { return }
        let observer = TouchObserver { [weak self] touches, phase in self?.show(touches, phase: phase) }
        window.addGestureRecognizer(observer)
        self.observer = observer
    }

    private func show(_ touches: Set<UITouch>, phase: UITouch.Phase) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            switch phase {
            case .began, .moved, .stationary:
                let circle = circles[key] ?? makeCircle()
                circles[key] = circle
                circle.position = point
            default:
                guard let circle = circles.removeValue(forKey: key) else { continue }
                circle.position = point
                CATransaction.setDisableActions(false)
                CATransaction.setCompletionBlock { circle.removeFromSuperlayer() }
                circle.opacity = 0
            }
        }
        CATransaction.commit()
    }

    private func makeCircle() -> CAShapeLayer {
        let circle = CAShapeLayer()
        circle.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        circle.path = UIBezierPath(ovalIn: circle.bounds.insetBy(dx: 1.5, dy: 1.5)).cgPath
        circle.fillColor = UIColor.white.withAlphaComponent(0.28).cgColor
        circle.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
        circle.lineWidth = 2
        layer.addSublayer(circle)
        return circle
    }
}

/// Sees every touch in the window and recognizes nothing: it doesn't cancel, delay or block any other touch handling.
private final class TouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let report: (Set<UITouch>, UITouch.Phase) -> Void

    init(report: @escaping (Set<UITouch>, UITouch.Phase) -> Void) {
        self.report = report
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, .began) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, .moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, .ended); finishIfIdle(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { report(touches, .cancelled); finishIfIdle(event) }

    private func finishIfIdle(_ event: UIEvent) {
        let active = event.allTouches?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !active { state = .failed }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
