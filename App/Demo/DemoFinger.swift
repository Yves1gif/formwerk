#if os(iOS)
import UIKit

/// The scripted demo's touch indicator: the same grey finger dot (44 pt) or blue Pencil tip (14 pt) as
/// `TouchShowcase`, in its own window above everything (sheets and popovers included). It never takes touches.
@MainActor
final class DemoFinger {
    private var window: UIWindow?
    private var dot: UIView?
    private(set) var pencil = false
    /// Where the dot is now (window points), nil while hidden.
    private(set) var position: CGPoint?
    /// Speed factor from `-formwerkDemoPace` (1 = default, 1.2 = 20 % slower).
    let pace: Double

    init(pace: Double) { self.pace = pace }

    func install(in scene: UIWindowScene) {
        guard window == nil else { return }
        let w = PassthroughWindow(windowScene: scene)
        w.windowLevel = .alert + 10
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false
        let root = UIViewController()
        root.view.backgroundColor = .clear
        root.view.isUserInteractionEnabled = false
        w.rootViewController = root
        w.isHidden = false
        window = w
    }

    /// Switches between finger dot and Pencil tip (hides the current one first).
    func use(pencil: Bool) async {
        guard pencil != self.pencil || dot == nil else { return }
        await hide()
        self.pencil = pencil
    }

    /// Shows the dot at a point (fades in).
    func show(at p: CGPoint) async {
        guard let host = window?.rootViewController?.view else { return }
        if dot == nil {
            let d = Self.makeDot(pencil: pencil)
            host.addSubview(d)
            dot = d
        }
        guard let dot else { return }
        dot.center = p
        position = p
        dot.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        dot.alpha = 0
        await animate(0.18) { dot.transform = .identity; dot.alpha = 0.85 }
    }

    func hide() async {
        guard let d = dot else { return }
        dot = nil
        position = nil
        await animate(0.25) { d.alpha = 0; d.transform = CGAffineTransform(scaleX: 1.4, y: 1.4) }
        d.removeFromSuperview()
    }

    /// Moves without animation (for paths stepped frame by frame).
    func set(_ p: CGPoint) {
        dot?.center = p
        position = p
    }

    /// Short press: the dot shrinks a little and darkens, the action runs at the bottom of the press.
    func press(_ action: () -> Void) async {
        guard let dot else { action(); return }
        await animate(0.1) { dot.transform = CGAffineTransform(scaleX: 0.78, y: 0.78); dot.alpha = 1 }
        action()
        await animate(0.16) { dot.transform = .identity; dot.alpha = 0.85 }
    }

    /// Presses and keeps holding (for drags); `release()` lets go.
    func pressDown() async {
        guard let dot else { return }
        await animate(0.1) { dot.transform = CGAffineTransform(scaleX: 0.82, y: 0.82); dot.alpha = 1 }
    }

    func release() async {
        guard let dot else { return }
        await animate(0.16) { dot.transform = .identity; dot.alpha = 0.85 }
    }

    private func animate(_ duration: Double, _ change: @escaping () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            UIView.animate(withDuration: duration * pace, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: change, completion: { _ in c.resume() })
        }
    }

    private static func makeDot(pencil: Bool) -> UIView {
        let size: CGFloat = pencil ? 14 : 44
        let v = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        v.isUserInteractionEnabled = false
        v.layer.cornerRadius = size / 2
        if pencil {
            v.backgroundColor = UIColor(red: 0.12, green: 0.37, blue: 0.84, alpha: 0.9)
            v.layer.borderColor = UIColor.white.cgColor
            v.layer.borderWidth = 2
        } else {
            v.backgroundColor = UIColor(white: 0.5, alpha: 0.35)
            v.layer.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
            v.layer.borderWidth = 2
        }
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.25
        v.layer.shadowRadius = 4
        v.layer.shadowOffset = .zero
        return v
    }
}

/// A window that never answers touches, so the app below works normally.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}
#endif
