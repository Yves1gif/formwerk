import SwiftUI

/// Scripted demo for tutorial videos: launch with `-formwerkDemo <chapter>` (see `DemoChapter`).
/// Nothing here changes the app while that argument is absent.
enum DemoMode {
    /// The chapter name from the launch arguments, read once.
    static let chapterName: String? = UserDefaults.standard.string(forKey: "formwerkDemo")
    static var isActive: Bool { chapterName != nil }
}

extension View {
    /// Demo only: reports where this control is on screen, so the scripted demo can move its touch dot there.
    /// `perform` is the control's own action, for controls whose action lives in private view state.
    /// Without `-formwerkDemo` this adds nothing to the view.
    func demoAnchor(_ id: String, perform: (() -> Void)? = nil) -> some View {
        modifier(DemoAnchorModifier(id: id, perform: perform))
    }
}

struct DemoAnchorModifier: ViewModifier {
    let id: String
    let perform: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if DemoMode.isActive {
            content.background(DemoAnchorView(id: id, perform: perform).allowsHitTesting(false))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
import UIKit

/// Where the anchored controls are: weak UIViews behind them, converted to window points when asked.
@MainActor
final class DemoAnchors {
    static let shared = DemoAnchors()

    private final class Entry {
        weak var view: UIView?
        var perform: (() -> Void)?
        init(view: UIView, perform: (() -> Void)?) { self.view = view; self.perform = perform }
    }

    private var entries: [String: [Entry]] = [:]

    func register(_ id: String, view: UIView, perform: (() -> Void)?) {
        var list = (entries[id] ?? []).filter { $0.view != nil }
        if let e = list.first(where: { $0.view === view }) {
            e.perform = perform
        } else {
            list.append(Entry(view: view, perform: perform))
        }
        entries[id] = list
    }

    private func visible(_ id: String) -> Entry? {
        (entries[id] ?? []).last { e in
            guard let v = e.view, let w = v.window, !v.isHidden, v.bounds.width > 0 else { return false }
            let f = v.convert(v.bounds, to: nil)
            return w.bounds.intersects(f)
        }
    }

    /// The control's frame in window coordinates, if it is on screen.
    func frame(_ id: String) -> CGRect? {
        guard let v = visible(id)?.view else { return nil }
        return v.convert(v.bounds, to: nil)
    }

    /// The control's own action (only for anchors that registered one).
    func perform(_ id: String) -> Bool {
        guard let p = visible(id)?.perform else { return false }
        p()
        return true
    }
}

private struct DemoAnchorView: UIViewRepresentable {
    let id: String
    let perform: (() -> Void)?

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        DemoAnchors.shared.register(id, view: v, perform: perform)
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        DemoAnchors.shared.register(id, view: v, perform: perform)
    }
}
#endif
