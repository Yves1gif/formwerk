#if os(iOS)
import MetalKit
import SwiftUI
import UIKit

/// Plays one tutorial chapter by itself, at a calm human pace, for screen recordings:
///
///     xcrun simctl launch --console-pty booted com.yvesf.formwerk -formwerkDemo first-part
///
/// A touch dot glides to the real on-screen control (found through `.demoAnchor`), presses it, and then the
/// step runs through the same model calls the control makes. When the chapter is over (plus a 1 s hold) the app
/// prints `FORMWERK_DEMO_DONE` to stdout and posts the Darwin notification `com.yvesf.formwerk.demo.done`.
/// Optional: `-formwerkDemoPace 1.2` plays everything 20 % slower (0.8 = faster).
@MainActor
final class DemoDirector {
    static let shared = DemoDirector()

    static var requested: Bool { DemoMode.isActive }

    /// The open editor's model and the editor's own sheet switches (set by `.demoHooks`).
    struct Hooks {
        let model: EditorModel
        let showPrint: Binding<Bool>
        let showRender: Binding<Bool>
        let showTutorials: Binding<Bool>
        let tutorial: Binding<TutorialRun?>
    }

    private(set) var hooks: Hooks?
    let pace: Double
    lazy var finger = DemoFinger(pace: pace)
    /// Keeps the helper model that writes the STL for the import chapter alive while it builds.
    var helperModel: EditorModel?

    private init() {
        let p = UserDefaults.standard.double(forKey: "formwerkDemoPace")
        pace = p > 0.2 && p < 5 ? p : 1
    }

    var model: EditorModel { hooks!.model }

    // MARK: - Launch

    /// Called from `FormwerkApp.init` when `-formwerkDemo` is set.
    static func launch() {
        // No welcome sheet, no tutorial coach, no iPhone notice. Registered defaults are not saved,
        // so the simulator's real settings stay as they are.
        UserDefaults.standard.register(defaults: ["welcomeSeen": true, "tutorialDone": true, "smallPhoneNoticeSeen": true])
        guard let name = DemoMode.chapterName, let chapter = DemoChapter(rawValue: name) else {
            print("FORMWERK_DEMO_ERROR unknown chapter \(DemoMode.chapterName ?? "")."
                  + " Use one of: \(DemoChapter.allCases.map(\.rawValue).joined(separator: ", "))")
            return
        }
        Task { @MainActor in await shared.run(chapter) }
    }

    func attach(_ h: Hooks) {
        if hooks?.model !== h.model { hooks = h }
    }

    private func run(_ chapter: DemoChapter) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)  // the launch scene comes up first
        // -formwerkDemoLandscape YES: turn the iPad sideways first, so a 16:9 video shows it large.
        if UserDefaults.standard.bool(forKey: "formwerkDemoLandscape"),
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { e in
                print("FORMWERK_DEMO_WARNING landscape: \(e.localizedDescription)")
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        let design = await chapter.prepareDesign(self)
        guard present(design) else { print("FORMWERK_DEMO_ERROR no window"); signalDone(); return }
        // Wait for the editor to appear and its first build.
        var tries = 0
        while hooks == nil && tries < 200 { try? await Task.sleep(nanoseconds: 50_000_000); tries += 1 }
        guard hooks != nil else { print("FORMWERK_DEMO_ERROR editor did not open"); signalDone(); return }
        await waitBuilt()
        if let scene = editorWindow?.windowScene { finger.install(in: scene) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        // Marks where the usable footage starts, so the recording script can cut the launch away.
        print("FORMWERK_DEMO_START"); fflush(stdout)
        await chapter.play(self)
        await finger.hide()
        await wait(1.0)
        signalDone()
    }

    private func present(_ design: Design) -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene.windows.first?.rootViewController
        else { return false }
        var top = root
        while let p = top.presentedViewController { top = p }
        let host = UIHostingController(rootView: NavigationStack { EditorView(document: FormwerkDocument(design: design)) })
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: false)
        return true
    }

    private func signalDone() {
        print("FORMWERK_DEMO_DONE")
        fflush(stdout)
        NSLog("FORMWERK_DEMO_DONE")
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("com.yvesf.formwerk.demo.done" as CFString), nil, nil, true)
    }

    // MARK: - Time

    func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds * pace, 0) * 1_000_000_000))
    }

    /// Waits until the model has finished building (at most `timeout` seconds).
    func waitBuilt(timeout: Double = 30) async {
        try? await Task.sleep(nanoseconds: 150_000_000)
        let start = Date()
        while model.isBuilding && Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - Windows and points

    /// The app's window (not the dot's).
    var editorWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows).filter { $0.windowLevel < .alert }
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    private var metalView: MTKView? {
        guard let w = editorWindow else { return nil }
        return Self.find(in: w) { $0 is MTKView } as? MTKView
    }

    /// 3D-view point → window point.
    func windowPoint(_ viewport: CGPoint) -> CGPoint {
        guard let v = metalView else { return viewport }
        return v.convert(viewport, to: nil)
    }

    /// Window point → 3D-view point.
    func viewportPoint(_ window: CGPoint) -> CGPoint {
        guard let v = metalView else { return window }
        return v.convert(window, from: nil)
    }

    /// Where a world point shows in the 3D view (viewport points).
    func project(_ p: Vec3) -> CGPoint? {
        guard let r = model.renderer else { return nil }
        return r.camera.project(p, size: r.viewSize)
    }

    /// Where a point of the open sketch shows in the 3D view.
    func sketchPoint(_ local: Vec2) -> CGPoint? { model.screenPoint(local) }

    var windowSize: CGSize { editorWindow?.bounds.size ?? CGSize(width: 1376, height: 1032) }

    static func find(in view: UIView, where match: (UIView) -> Bool) -> UIView? {
        if match(view) { return view }
        for s in view.subviews { if let f = find(in: s, where: match) { return f } }
        return nil
    }

    static func findAll(in view: UIView, where match: (UIView) -> Bool) -> [UIView] {
        var out: [UIView] = []
        func walk(_ v: UIView) {
            if match(v) { out.append(v) }
            for s in v.subviews { walk(s) }
        }
        walk(view)
        return out
    }

    /// A UIKit control by its accessibility label (navigation bar buttons, whose SwiftUI modifiers may not survive).
    private func frame(accessibilityLabel label: String) -> CGRect? {
        guard let w = editorWindow else { return nil }
        let hits = Self.findAll(in: w) { v in
            !v.isHidden && v.alpha > 0.01 && v.accessibilityLabel == label && v.bounds.width > 4 && v.bounds.width < 400
        }
        return hits.last.map { $0.convert($0.bounds, to: nil) }
    }

    /// Where a control is: its anchor, else a UIKit view with that accessibility label, else a rough guess.
    func frame(of anchor: String, label: String? = nil, guess: CGPoint? = nil) -> CGRect? {
        if let f = DemoAnchors.shared.frame(anchor) { return f }
        if let label, let f = frame(accessibilityLabel: label) { return f }
        if let g = guess { return CGRect(x: g.x - 1, y: g.y - 1, width: 2, height: 2) }
        return nil
    }

    // MARK: - Dot movement

    /// Glides the dot to a window point along a gentle curve (ease-in-out). Shows it first if needed.
    /// `step` gets every intermediate point (used to hover the 3D view while drawing).
    func glide(to p: CGPoint, duration: Double = 0.55, step: ((CGPoint) -> Void)? = nil) async {
        if finger.position == nil {
            let size = windowSize
            let start = CGPoint(x: min(p.x + 90, size.width - 40), y: min(p.y + 120, size.height - 40))
            await finger.show(at: start)
        }
        guard let from = finger.position else { return }
        let d = hypot(p.x - from.x, p.y - from.y)
        if d < 2 { finger.set(p); step?(p); return }
        // A slight bow, like a hand moving, not a robot.
        let mid = CGPoint(x: (from.x + p.x) / 2, y: (from.y + p.y) / 2)
        let normal = CGPoint(x: -(p.y - from.y) / d, y: (p.x - from.x) / d)
        let bow = min(d * 0.08, 40)
        let control = CGPoint(x: mid.x + normal.x * bow, y: mid.y + normal.y * bow)
        let time = max(duration * min(max(d / 500, 0.6), 1.3), 0.25)
        await trace(time) { t in
            let a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t
            return CGPoint(x: a * from.x + b * control.x + c * p.x, y: a * from.y + b * control.y + c * p.y)
        } step: { step?($0) }
    }

    /// Moves the dot along `curve(t)` (t eased 0…1) at about 60 frames per second.
    func trace(_ duration: Double, eased: Bool = true, curve: (Double) -> CGPoint, step: (CGPoint) -> Void) async {
        let total = max(duration * pace, 0.05)
        let start = CACurrentMediaTime()
        while true {
            let raw = min((CACurrentMediaTime() - start) / total, 1)
            let t = eased ? Camera.ease(raw) : raw
            let p = curve(t)
            finger.set(p)
            step(p)
            if raw >= 1 { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }

    /// Points along a polyline, `t` 0…1 by length.
    static func along(_ pts: [CGPoint], _ t: Double) -> CGPoint {
        guard pts.count > 1 else { return pts.first ?? .zero }
        var lengths: [Double] = []
        for i in 1..<pts.count { lengths.append(hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
        let total = lengths.reduce(0, +)
        var goal = t * total
        for i in 0..<lengths.count {
            if goal <= lengths[i] || i == lengths.count - 1 {
                let f = lengths[i] > 0 ? min(goal / lengths[i], 1) : 1
                return CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * f, y: pts[i].y + (pts[i + 1].y - pts[i].y) * f)
            }
            goal -= lengths[i]
        }
        return pts.last!
    }

    // MARK: - Taps

    /// Glides to a control and presses it. `action` runs at the bottom of the press; without one, the anchor's
    /// own registered action runs. `at` picks a spot inside the control (e.g. the trailing picker of a row).
    @discardableResult
    func tap(_ anchor: String, label: String? = nil, guess: CGPoint? = nil, at unit: UnitPoint = .center,
             after: Double = 0.25, action: (() -> Void)? = nil) async -> Bool {
        guard let f = frame(of: anchor, label: label, guess: guess) else {
            print("FORMWERK_DEMO_WARNING anchor \(anchor) not on screen")
            if let action { action() } else { _ = DemoAnchors.shared.perform(anchor) }
            await wait(after)
            return false
        }
        let p = CGPoint(x: f.minX + f.width * unit.x, y: f.minY + f.height * unit.y)
        await glide(to: p)
        await finger.press {
            if let action { action() } else if !DemoAnchors.shared.perform(anchor) {
                print("FORMWERK_DEMO_WARNING anchor \(anchor) has no action")
            }
        }
        await wait(after)
        return true
    }

    /// Glides to a 3D-view point and presses it; `action` gets the viewport point.
    func tapViewport(_ vp: CGPoint, hover: Bool = false, after: Double = 0.2, action: (CGPoint) -> Void) async {
        let target = windowPoint(vp)
        var hoverStep: ((CGPoint) -> Void)? = nil
        if hover {
            hoverStep = { [weak self] p in
                guard let self else { return }
                self.model.viewportHover(self.viewportPoint(p))
            }
        }
        await glide(to: target, step: hoverStep)
        await finger.press { action(vp) }
        await wait(after)
    }

    /// A real tap on the 3D view, through the same entry point as a finger, mouse or Pencil.
    func viewportTap(_ vp: CGPoint, touch: ViewportTouch = .pointer, hover: Bool = false, after: Double = 0.2) async {
        await tapViewport(vp, hover: hover, after: after) { [weak self] p in
            self?.model.viewportTap(p, extend: false, touch: touch)
        }
    }

    /// Presses at the start of `path` (viewport points), follows it, lets go. The 3D view gets began/moved/ended
    /// like a real drag.
    func dragViewport(_ path: [CGPoint], duration: Double, touch: ViewportTouch = .pointer) async {
        guard let first = path.first else { return }
        await glide(to: windowPoint(first))
        await finger.pressDown()
        let began = model.viewportDragBegan(first, touch: touch)
        let windowPath = path.map(windowPoint)
        await trace(duration) { t in Self.along(windowPath, t) } step: { [weak self] p in
            guard let self, began else { return }
            self.model.viewportDragMoved(self.viewportPoint(p))
        }
        if began { model.viewportDragEnded(path.last!) }
        await finger.release()
    }

    /// Turns the camera with an orbit drag of the dot; the camera follows the dot frame by frame.
    func orbitDrag(to target: Camera, start: CGPoint? = nil, dx: CGFloat = 220, dy: CGFloat = -50, duration: Double = 1.4) async {
        guard let r = model.renderer else { return }
        let size = windowSize
        let s = start ?? CGPoint(x: size.width * 0.40, y: size.height * 0.64)
        await glide(to: s)
        await finger.pressDown()
        r.stopInertia()
        let from = r.camera
        let end = CGPoint(x: s.x + dx, y: s.y + dy)
        let total = max(duration * pace, 0.05)
        let t0 = CACurrentMediaTime()
        while true {
            let raw = min((CACurrentMediaTime() - t0) / total, 1)
            let e = Camera.ease(raw)
            finger.set(CGPoint(x: s.x + (end.x - s.x) * e, y: s.y + (end.y - s.y) * e))
            r.camera = Camera.interpolate(from, target, raw)  // eases the same way
            if raw >= 1 { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        r.camera = target
        await finger.release()
    }

    // MARK: - Typing

    /// The text field with keyboard focus.
    var focusedField: UITextField? {
        guard let w = editorWindow else { return nil }
        return Self.find(in: w) { ($0 as? UITextField)?.isFirstResponder == true } as? UITextField
    }

    /// The text field inside an anchored control.
    func field(in anchor: String) -> UITextField? {
        guard let w = editorWindow, let f = DemoAnchors.shared.frame(anchor) else { return nil }
        let fields = Self.findAll(in: w) { v in
            guard v is UITextField, !v.isHidden, v.window != nil else { return false }
            let r = v.convert(v.bounds, to: nil)
            return f.contains(CGPoint(x: r.midX, y: r.midY))
        }
        return fields.first as? UITextField
    }

    /// Taps a field, selects what is in it, and types `text` key by key. The software keyboard stays away,
    /// as with a hardware keyboard. Returns false when there was no field to type into.
    @discardableResult
    func type(_ text: String, into field: UITextField?, tapFirst: Bool = true) async -> Bool {
        guard let tf = field else { return false }
        tf.inputView = UIView(frame: .zero)
        tf.inputAssistantItem.leadingBarButtonGroups = []
        tf.inputAssistantItem.trailingBarButtonGroups = []
        if tapFirst {
            let f = tf.convert(tf.bounds, to: nil)
            await glide(to: CGPoint(x: f.midX, y: f.midY))
            await finger.press { _ = tf.becomeFirstResponder() }
        } else if !tf.isFirstResponder {
            _ = tf.becomeFirstResponder()
        }
        tf.reloadInputViews()
        await wait(0.25)
        if let all = tf.textRange(from: tf.beginningOfDocument, to: tf.endOfDocument) { tf.selectedTextRange = all }
        await wait(0.25)
        for ch in text {
            tf.insertText(String(ch))
            await wait(0.2)
        }
        await wait(0.2)
        return true
    }

    /// Ends typing in a field (like tapping elsewhere): the field commits its value.
    func endTyping(_ tf: UITextField?) {
        tf?.resignFirstResponder()
    }

    // MARK: - Camera

    /// Frames the design (or `box`) from a direction; `zoom` > 1 backs off.
    func framedCamera(box: Box3? = nil, yaw: Double = -.pi / 3.2, pitch: Double = 0.5, zoom: Double = 1.2) -> Camera? {
        guard let r = model.renderer else { return nil }
        var b = box ?? model.output.bounds
        if b.isEmpty { b = Box3(min: Vec3(-40, -40, 0), max: Vec3(40, 40, 20)) }
        var cam = r.camera
        cam.yaw = yaw
        cam.pitch = pitch
        cam.fit(b, aspect: Double(r.viewSize.width / max(r.viewSize.height, 1)))
        cam.distance *= zoom
        return cam
    }

    func frame(box: Box3? = nil, yaw: Double = -.pi / 3.2, pitch: Double = 0.5, zoom: Double = 1.2, duration: Double = 0) {
        guard let r = model.renderer, let cam = framedCamera(box: box, yaw: yaw, pitch: pitch, zoom: zoom) else { return }
        if duration <= 0 { r.camera = cam } else { r.animate(to: cam, duration: duration * pace) }
    }

    // MARK: - Model helpers

    var body: BuiltBody? { model.output.bodies.first }

    /// The biggest flat face looking roughly along `normal`.
    func face(_ normal: Vec3, in b: BuiltBody? = nil) -> FaceInfo? {
        guard let b = b ?? body else { return nil }
        return b.faces.filter { $0.isPlanar && $0.normal.dot(normal) > 0.9 }.max { $0.area < $1.area }
    }

    /// Selects a face like a tap on it (the dot goes to the face centre first).
    func tapFace(_ f: FaceInfo, of b: BuiltBody, after: Double = 0.3) async {
        guard let p = project(f.centroid) else { return }
        await tapViewport(p, after: after) { [weak self] _ in
            self?.model.selection = [.face(body: b.id, face: f.index)]
        }
    }

    /// Adds an edge to the selection like a tap on it.
    func tapEdge(_ e: EdgeInfo, of b: BuiltBody, after: Double = 0.3) async {
        guard let p = project(e.midpoint) else { return }
        await tapViewport(p, after: after) { [weak self] _ in
            self?.model.toggle(.edge(body: b.id, edge: e.index), extend: true)
        }
    }
}

// MARK: - Editor hook

extension View {
    /// Demo only: hands the editor's model and sheet switches to the demo director. No effect without `-formwerkDemo`.
    func demoHooks(model: EditorModel, showPrint: Binding<Bool>, showRender: Binding<Bool>,
                   showTutorials: Binding<Bool>, tutorial: Binding<TutorialRun?>) -> some View {
        modifier(DemoHooksModifier(model: model, showPrint: showPrint, showRender: showRender,
                                   showTutorials: showTutorials, tutorial: tutorial))
    }
}

struct DemoHooksModifier: ViewModifier {
    let model: EditorModel
    let showPrint: Binding<Bool>
    let showRender: Binding<Bool>
    let showTutorials: Binding<Bool>
    let tutorial: Binding<TutorialRun?>

    @ViewBuilder
    func body(content: Content) -> some View {
        if DemoMode.isActive {
            content.onAppear {
                DemoDirector.shared.attach(.init(model: model, showPrint: showPrint, showRender: showRender,
                                                 showTutorials: showTutorials, tutorial: tutorial))
            }
        } else {
            content
        }
    }
}
#else
import SwiftUI

extension View {
    func demoHooks(model: EditorModel, showPrint: Binding<Bool>, showRender: Binding<Bool>,
                   showTutorials: Binding<Bool>, tutorial: Binding<TutorialRun?>) -> some View { self }
}
#endif
