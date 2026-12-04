#if os(iOS)
import UIKit

/// Recording aid for tutorial videos: launch with `-formwerkShowTouches YES` and every finger shows
/// as a soft grey dot and the Apple Pencil as a small blue tip, like Apple's own demo videos.
/// It only watches events; nothing in the app behaves differently.
@MainActor
enum TouchShowcase {
    static var requested: Bool { UserDefaults.standard.bool(forKey: "formwerkShowTouches") }

    private static var installed = false

    static func install() {
        guard requested, !installed else { return }
        installed = true
        // Swap UIWindow.sendEvent once so every window reports its touches to the overlay.
        guard let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let replacement = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.formwerk_sendEvent(_:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    fileprivate static var dots: [ObjectIdentifier: UIView] = [:]

    fileprivate static func handle(_ event: UIEvent, in window: UIWindow) {
        guard event.type == .touches, let touches = event.allTouches else { return }
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let p = touch.location(in: window)
            switch touch.phase {
            case .began, .regionEntered:
                let dot = makeDot(pencil: touch.type == .pencil)
                dot.center = p
                window.addSubview(dot)
                dots[id] = dot
                UIView.animate(withDuration: 0.12) { dot.transform = .identity; dot.alpha = 1 }
            case .moved, .stationary, .regionMoved:
                dots[id]?.center = p
                if let d = dots[id] { window.bringSubviewToFront(d) }
            case .ended, .cancelled, .regionExited:
                if let dot = dots.removeValue(forKey: id) {
                    UIView.animate(withDuration: 0.25, animations: {
                        dot.alpha = 0; dot.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
                    }, completion: { _ in dot.removeFromSuperview() })
                }
            @unknown default: break
            }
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
        v.alpha = 0
        v.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        return v
    }
}

extension UIWindow {
    /// Exchanged with `sendEvent(_:)` by `TouchShowcase.install()`; calling it calls the original.
    @objc fileprivate func formwerk_sendEvent(_ event: UIEvent) {
        formwerk_sendEvent(event)
        MainActor.assumeIsolated { TouchShowcase.handle(event, in: self) }
    }
}
#endif
