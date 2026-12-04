#if os(iOS)
import SwiftUI
import UIKit

/// The tutorial chapters the demo can play (`-formwerkDemo <rawValue>`), one per chapter of
/// Marketing/Videos/Formwerk/Drehbuch_Tutorial-und-Promo.md.
enum DemoChapter: String, CaseIterable {
    case firstPart = "first-part"
    case sketches
    case holesText = "holes-text"
    case templates
    case importMesh = "import"
    case sweepLoft = "sweep-loft"
    case print
    case render
    case pencil
    case tutorials

    /// The design the editor opens with.
    @MainActor func prepareDesign(_ d: DemoDirector) async -> Design {
        switch self {
        case .firstPart, .sketches, .pencil, .tutorials:
            return Design()
        case .importMesh:
            d.importURL = await d.makeSTL(Templates.wallBracket(), name: "corner-bracket")
            return Design()
        case .holesText:
            return Templates.wallBracket()
        case .templates, .render:
            return Templates.phoneStand()
        case .sweepLoft:
            // The drawer handle before its sweep: the bar's cross-section and the U path, nothing else yet.
            var h = Templates.drawerHandle()
            h.features = Array(h.features.prefix(2))
            return h
        case .print:
            // The open box upside down: the floor hangs over the walls, so the check finds overhangs.
            return await d.flippedUpsideDown(Templates.box())
        }
    }

    @MainActor func play(_ d: DemoDirector) async {
        switch self {
        case .firstPart: await d.playFirstPart()
        case .sketches: await d.playSketches()
        case .holesText: await d.playHolesText()
        case .templates: await d.playTemplates()
        case .importMesh: await d.playImport()
        case .sweepLoft: await d.playSweep()
        case .print: await d.playPrint()
        case .render: await d.playRender()
        case .pencil: await d.playPencil()
        case .tutorials: await d.playTutorials()
        }
    }
}

extension DemoDirector {
    private static var importURLStorage: URL?
    var importURL: URL? {
        get { Self.importURLStorage }
        set { Self.importURLStorage = newValue }
    }

    // MARK: - Preparation helpers

    /// Builds `design` in a hidden editor model (on the normal build worker).
    func buildHidden(_ design: Design) async -> EditorModel {
        let m = EditorModel(document: FormwerkDocument(design: design))
        helperModel = m
        try? await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        while (m.isBuilding || m.output.bodies.isEmpty) && Date().timeIntervalSince(start) < 30 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return m
    }

    /// Writes `design` as an STL into the temporary folder, like a file downloaded from a model site.
    func makeSTL(_ design: Design, name: String) async -> URL? {
        let m = await buildHidden(design)
        let url: URL? = await withCheckedContinuation { c in
            m.export(.stl, quality: .normal, name: name) { file in c.resume(returning: file?.url) }
        }
        helperModel = nil
        if url == nil { print("FORMWERK_DEMO_WARNING could not write the STL") }
        return url
    }

    /// The design with one more step that turns it upside down (top face on the bed).
    func flippedUpsideDown(_ design: Design) async -> Design {
        let m = await buildHidden(design)
        var d = design
        if let t = m.bedTransform(bodies: m.output.bodies, downNormal: Vec3(0, 0, 1)) {
            d.features.append(Feature(name: d.nextName(for: .transform), operation: .transform(t)))
        }
        helperModel = nil
        return d
    }

    // MARK: - Script helpers

    private func done() async {
        await tap("panel.done") { [model] in model.applyTool() }
        await waitBuilt()
    }

    /// Types into the field inside an anchored control, then leaves the field (it commits like a tap elsewhere).
    private func typeInField(_ anchor: String, _ text: String) async {
        let tf = field(in: anchor)
        if tf == nil { print("FORMWERK_DEMO_WARNING no text field in \(anchor)") }
        await type(text, into: tf)
        endTyping(tf)
        await wait(0.15)
    }

    /// Types a value into the dimension that is open for typing, then commits it (like Return).
    private func typeDimension(_ text: String) async {
        var tf: UITextField?
        for _ in 0..<20 {
            tf = focusedField
            if tf != nil { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let id = model.sketch?.editingDimension
        await type(text, into: tf, tapFirst: false)
        if let id, let v = Double(text) { model.setDimension(id, value: v) }
        await wait(0.3)
    }

    /// Changes the open hole tool.
    private func updateHole(_ change: (inout HoleFeature) -> Void) {
        model.updateTool { t in
            if case .hole(var h) = t.feature.operation { change(&h); t.feature.operation = .hole(h) }
        }
    }

    private var sketchLines: [(SketchCurve, Vec2, Vec2)] {
        guard let sk = model.sketch?.sketch else { return [] }
        return sk.curves.filter { $0.kind == .line }.map { c in let (a, b) = sk.lineEnds(c); return (c, a, b) }
    }

    /// The sketch point closest to `p` (its real, solved position).
    private func sketchPointNear(_ p: Vec2) -> Vec2 {
        guard let sk = model.sketch?.sketch else { return p }
        return sk.points.filter { $0.id != Sketch.originID }.min { ($0.position - p).length < ($1.position - p).length }?.position ?? p
    }

    /// Taps a sketch position (sketch plane coordinates) with the hover following the dot.
    private func tapSketch(_ p: Vec2, touch: ViewportTouch = .pointer, after: Double = 0.12) async {
        guard let sp = sketchPoint(p) else { return }
        await viewportTap(sp, touch: touch, hover: true, after: after)
    }

    private func toolbarGuess(_ fromRight: CGFloat) -> CGPoint {
        CGPoint(x: windowSize.width - fromRight, y: 44)
    }

    // MARK: 1 · Your first part (≈ 20 s)

    func playFirstPart() async {
        let m = model
        await wait(0.6)
        await tap("empty.sketch") { m.startSketch() }
        await wait(0.8)  // the view turns to look down on the ground
        await tap("sketch.rectangle") { m.setSketchTool(.rectangle) }
        if let a = sketchPoint(Vec2(-15, -8)), let b = sketchPoint(Vec2(15, 8)) {
            await dragViewport([a, b], duration: 1.1)
        }
        await wait(0.3)

        // Tap a side, type the size: 40 by 20.
        await tap("sketch.dimension") { m.setSketchTool(.dimension) }
        if let bottom = sketchLines.filter({ abs($0.1.y - $0.2.y) < 1e-6 }).min(by: { $0.1.y < $1.1.y }),
           let p = sketchPoint((bottom.1 + bottom.2) / 2) {
            await viewportTap(p)
            await typeDimension("40")
        }
        if let right = sketchLines.filter({ abs($0.1.x - $0.2.x) < 1e-6 }).max(by: { $0.1.x < $1.1.x }),
           let p = sketchPoint((right.1 + right.2) / 2) {
            await viewportTap(p)
            await typeDimension("20")
        }
        await tap("sketch.done") { m.finishSketch() }
        await waitBuilt()

        // Turn the view to see it in 3D.
        if let cam = framedCamera(box: Box3(min: Vec3(-20, -10, 0), max: Vec3(20, 10, 10)), yaw: -.pi / 3.4, pitch: 0.55, zoom: 1.7) {
            await orbitDrag(to: cam, dx: 200, dy: -90, duration: 1.1)
        }
        await tap("ctx.ext") { m.start(.extrude) }
        await waitBuilt()
        await wait(0.3)

        // Pull the arrow up, then type 10 to be exact.
        if let h = m.handles.first, let tip = project(m.handleTip(h)) {
            await dragViewport([tip, CGPoint(x: tip.x, y: tip.y - 70)], duration: 0.9)
            await waitBuilt()
        }
        await typeInField("field.height", "10")
        m.updateTool { t in
            if case .extrude(var e) = t.feature.operation, e.distance != 10 { e.distance = 10; t.feature.operation = .extrude(e) }
        }
        await waitBuilt()
        await wait(0.3)
        await done()
        await wait(0.4)

        // Two edges, then Fillet (2 mm).
        if let b = body {
            let vertical = b.edges.filter { $0.kind == .line && abs($0.start.z - $0.end.z) > 5 }
            let minY = vertical.map(\.midpoint.y).min() ?? 0
            let front = vertical.filter { abs($0.midpoint.y - minY) < 0.5 }.sorted { $0.midpoint.x < $1.midpoint.x }
            for e in front.prefix(2) { await tapEdge(e, of: b, after: 0.2) }
        }
        await tap("ctx.fil") { m.start(.fillet) }
        await waitBuilt()
        await wait(0.8)
        await done()
        await wait(0.4)
    }

    // MARK: 2 · Precise sketches (≈ 20 s)

    func playSketches() async {
        let m = model
        await wait(0.5)
        await tap("empty.sketch") { m.startSketch() }
        await wait(0.8)

        // Lines snap to straight angles; the symbols show the rules that hold.
        await tap("sketch.line") { m.setSketchTool(.line) }
        for p in [Vec2(-25, -15), Vec2(25, -15), Vec2(25, 5), Vec2(0, 18), Vec2(-25, 5)] {
            await tapSketch(p)
        }
        await tapSketch(sketchPointNear(Vec2(-25, -15)))  // close the outline
        await wait(0.2)

        // A circle, then its size.
        await tap("sketch.circle") { m.setSketchTool(.circle) }
        await tapSketch(Vec2(0, -1))
        await tapSketch(Vec2(6, -1))
        await tap("sketch.dimension") { m.setSketchTool(.dimension) }
        if let p = sketchPoint(Vec2(0, 5)) {  // on the circle, away from its centre
            let circle = model.sketch?.sketch.curves.first { $0.kind == .circle }
            let r = circle.map { model.sketch!.sketch.radius(of: $0) } ?? 6
            let center = circle.map { model.sketch!.sketch.position($0.a) } ?? Vec2(0, -1)
            await viewportTap(sketchPoint(center + Vec2(0, r)) ?? p)
            await typeDimension("10")
        }

        // Round Corner at the top.
        await tap("sketch.modify") { m.setSketchTool(.fillet) }
        await tapSketch(sketchPointNear(Vec2(0, 18)))
        await typeDimension("6")

        // Offset: select the outline, make a wall 2 mm outside it.
        await tap("sketch.select") { m.setSketchTool(.select) }
        if let bottom = sketchLines.filter({ abs($0.1.y - $0.2.y) < 1e-6 }).min(by: { $0.1.y < $1.1.y }) {
            await tapSketch((bottom.1 + bottom.2) / 2)
        }
        await wait(0.2)
        await tap("ctx.off") { m.offsetSketchSelection() }
        await wait(1.0)
        await tap("sketch.done") { m.finishSketch() }
        await waitBuilt()
        await wait(0.3)
    }

    // MARK: 3 · Holes, threads and text (≈ 17 s)

    func playHolesText() async {
        let m = model
        frame(yaw: -.pi / 3.6, pitch: 0.6, zoom: 1.15)
        await wait(0.7)
        if let b = body, let f = face(Vec3(0, 0, 1), in: b) { await tapFace(f, of: b) }
        await tap("ctx.hole") { m.start(.hole) }
        await waitBuilt()
        await wait(0.4)
        await tap("hole.kind", at: UnitPoint(x: 0.88, y: 0.5)) { [weak self] in self?.updateHole { $0.kind = .countersink } }
        await waitBuilt()
        await wait(0.9)
        await tap("hole.thread", at: UnitPoint(x: 0.88, y: 0.5)) { [weak self] in
            self?.updateHole { $0.apply(PrintThread(size: "M3", kind: .heatSetInsert)) }
        }
        await waitBuilt()
        await wait(0.9)
        await done()
        await wait(0.3)

        // A keychain: text on the top face, raised 1 mm.
        await finger.hide()
        var k = Templates.keychain(text: "LEA")
        k.features.removeAll { if case .text = $0.operation { return true } else { return false } }
        m.commit(k, action: "Keychain")
        await waitBuilt()
        frame(yaw: -.pi / 2.4, pitch: 0.85, zoom: 1.05)
        await wait(0.6)
        if let b = body, let f = face(Vec3(0, 0, 1), in: b) { await tapFace(f, of: b) }
        await tap("ctx.txt") { m.start(.text) }
        m.updateTool { t in
            if case .text(var x) = t.feature.operation { x.size = 6; t.feature.operation = .text(x) }
        }
        await waitBuilt()
        await wait(0.3)
        await typeInField("field.text", "LEA")
        m.updateTool { t in
            if case .text(var x) = t.feature.operation, x.text != "LEA" { x.text = "LEA"; t.feature.operation = .text(x) }
        }
        await waitBuilt()
        await wait(0.6)
        await done()
        await wait(0.3)
    }

    // MARK: 4 · Templates and the timeline (≈ 15 s)

    func playTemplates() async {
        let m = model
        frame(yaw: -.pi / 2.6, pitch: 0.45, zoom: 1.2)
        await wait(0.8)
        if let cam = framedCamera(yaw: -.pi / 4.2, pitch: 0.4, zoom: 1.2) {
            await orbitDrag(to: cam, dx: 230, dy: -30, duration: 1.6)
        }
        await wait(0.4)
        // Tap the cable gap step in the timeline and make the gap wider.
        if let gap = m.design.features.first(where: { $0.name == "Extrude 2" }) {
            await tap("chip.Extrude 2") { m.editFeature(gap.id) }
            await waitBuilt()
            await wait(0.9)
            await typeInField("field.height", "24")
            m.updateTool { t in
                if case .extrude(var e) = t.feature.operation, e.distance != 24 { e.distance = 24; t.feature.operation = .extrude(e) }
            }
            await waitBuilt()
            await wait(1.1)
            await done()
        }
        await wait(0.5)
        if let cam = framedCamera(yaw: -.pi / 2.8, pitch: 0.55, zoom: 1.2) {
            await orbitDrag(to: cam, dx: -200, dy: 40, duration: 1.5)
        }
        await wait(0.5)
    }

    // MARK: 5 · Import and remix (≈ 13 s)

    func playImport() async {
        let m = model
        await wait(0.6)
        await tap("empty.import") { [weak self] in
            if let u = self?.importURL { m.importFile(u) } else { print("FORMWERK_DEMO_WARNING no STL to import") }
        }
        let start = Date()
        while m.output.bodies.isEmpty && Date().timeIntervalSince(start) < 20 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await waitBuilt()
        frame(yaw: -.pi / 3.6, pitch: 0.55, zoom: 1.35, duration: 0.8)
        await wait(1.2)

        // Drill a hole in the shelf.
        if let b = body, let f = face(Vec3(0, 0, 1), in: b) { await tapFace(f, of: b) }
        await tap("ctx.hole") { m.start(.hole) }
        await waitBuilt()
        await wait(0.6)
        await done()
        await wait(0.3)

        // Add a block of your own.
        await tap("rail.shapes") {
            m.start(.box)
            m.updateTool { t in
                if case .primitive(var p) = t.feature.operation {
                    p.origin = Vec3(50, -15, 0); p.size = Vec3(16, 30, 12)
                    t.feature.operation = .primitive(p)
                }
            }
        }
        await waitBuilt()
        await wait(0.9)
        await done()
        await wait(0.4)
    }

    // MARK: 6 · Sweep (≈ 11 s)

    func playSweep() async {
        let m = model
        frame(box: Box3(min: Vec3(-10, -10, -8), max: Vec3(106, 10, 42)), yaw: -.pi / 2.7, pitch: 0.42, zoom: 1.1)
        await wait(0.6)
        guard m.design.features.count >= 2 else { return }
        let profile = m.design.features[0].id, path = m.design.features[1].id

        // Tap the shape, then Sweep, then the path.
        if let built = m.output.sketches[profile], let r = built.regions.first, let p = project(built.plane.world(r.samplePoint)) {
            await viewportTap(p)
        }
        if m.selectedRegions.isEmpty { m.selection = [.region(sketch: profile, index: 0)] }
        await wait(0.3)
        await tap("ctx.swp") { m.start(.sweep) }
        await wait(0.5)
        if let built = m.output.sketches[path], let p = project(built.plane.world(Vec2(48, 35))) {
            await viewportTap(p)
        }
        if case .sweep(var sw)? = m.tool?.feature.operation, sw.pathCurves.isEmpty,
           let sk = m.design.feature(path)?.sketch?.sketch, let first = sk.curves.first {
            sw.pathSketch = path
            sw.pathCurves = SweepPath.connected(to: first.id, in: sk)
            m.updateTool { $0.feature.operation = .sweep(sw) }
        }
        await waitBuilt()
        await wait(0.9)
        await done()
        await wait(0.3)
        if let cam = framedCamera(box: Box3(min: Vec3(-10, -10, -8), max: Vec3(106, 10, 42)), yaw: -.pi / 4, pitch: 0.3, zoom: 1.1) {
            await orbitDrag(to: cam, dx: 220, dy: 30, duration: 1.4)
        }
        await wait(0.4)
    }

    // MARK: 7 · Ready to print (≈ 18 s)

    func playPrint() async {
        let m = model
        frame(yaw: -.pi / 3.2, pitch: 0.35, zoom: 1.25)
        await wait(0.8)
        await tap("toolbar.print", label: "Print", guess: toolbarGuess(70)) { [weak self] in
            m.runPrintCheck()
            self?.hooks?.showPrint.wrappedValue = true
        }
        await wait(0.4)
        // The sheet covers the middle: come closer, so the part shows on both sides of it.
        frame(yaw: -.pi / 3.2, pitch: 0.35, zoom: 0.55, duration: 0.8)
        await wait(2.6)  // the check: overhangs in orange
        await tap("print.autoorient", label: "Auto-orient for least overhang") {
            withAnimation(Theme.Motion.smooth) { m.autoOrient() }
        }
        await waitBuilt()
        await wait(1.0)
        frame(yaw: -.pi / 3.2, pitch: 0.35, zoom: 0.55, duration: 0.8)
        await wait(1.6)  // check again: ready to print
        await scrollPresentedSheet()
        await tap("print.format.STL")
        await wait(0.5)
        await tap("print.format.3MF")
        await wait(0.6)
        // Up to the Export button, but not pressing it: the share sheet stays closed.
        if let f = frame(of: "print.export") { await glide(to: CGPoint(x: f.midX, y: f.midY)) }
        await wait(0.8)
    }

    /// A one-finger swipe up in the open sheet, scrolling it to the bottom.
    func scrollPresentedSheet() async {
        guard let w = editorWindow, var top = w.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        let scrolls = Self.findAll(in: top.view) { v in
            guard let s = v as? UIScrollView, s.isScrollEnabled, !s.isHidden else { return false }
            return s.contentSize.height > s.bounds.height + 20
        }.compactMap { $0 as? UIScrollView }
        guard let sv = scrolls.max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
        let maxY = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
        let fromY = sv.contentOffset.y
        guard maxY > fromY + 4 else { return }
        let f = sv.convert(sv.bounds, to: nil)
        let start = CGPoint(x: f.midX, y: f.midY + min(f.height * 0.3, 200))
        let travel = min(maxY - fromY, f.height * 0.6)
        await glide(to: start)
        await finger.pressDown()
        await trace(0.6) { t in CGPoint(x: start.x, y: start.y - travel * t) } step: { _ in }
        await finger.release()
        UIView.animate(withDuration: 0.5 * pace, delay: 0, options: [.curveEaseOut]) {
            sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: maxY)
        }
        await wait(0.6)
    }

    // MARK: 8 · Materials and pictures (≈ 10 s)

    func playRender() async {
        let m = model
        frame(yaw: -.pi / 2.7, pitch: 0.4, zoom: 1.25)
        await wait(0.6)
        await tap("toolbar.render", label: "Render", guess: toolbarGuess(220)) { [weak self] in
            self?.hooks?.showRender.wrappedValue = true
        }
        await wait(1.0)
        for mat in [RenderMaterial.plaSilk, .metal, .wood] {
            await tap("render.mat.\(mat.rawValue)") { m.setRenderMaterial(mat, for: m.materialTargets) }
            await wait(0.8)
        }
        for bg in [RenderBackground.studioDark, .werkBlue] {
            await tap("render.bg.\(bg.rawValue)") { m.renderBackground = bg }
            await wait(0.8)
        }
    }

    // MARK: 9 · Pencil (≈ 13 s)

    func playPencil() async {
        let m = model
        await wait(0.5)
        await tap("empty.sketch") { m.startSketch() }
        await wait(0.8)
        await finger.use(pencil: true)

        // The Pencil draws (the line tool is on): a triangle.
        for p in [Vec2(-22, -14), Vec2(22, -14), Vec2(0, 16)] {
            await tapSketch(p, touch: .pencil, after: 0.15)
        }
        await tapSketch(sketchPointNear(Vec2(-22, -14)), touch: .pencil, after: 0.3)

        // Squeeze: the tool palette opens at the tip; pick Circle.
        if let tip = finger.position {
            PencilPaletteState.shared.show(at: tip, for: m)
            await wait(1.0)
            let size = windowSize
            let ring: CGFloat = 76 * 2 + 46  // ring diameter (PencilPaletteRing)
            let margin: CGFloat = ring / 2 + 8
            let center = CGPoint(x: min(max(tip.x, margin), max(size.width - margin, margin)),
                                 y: min(max(tip.y, margin), max(size.height - margin, margin)))
            let a = -Double.pi / 2 + 3 * 2 * Double.pi / 9  // Circle is the 4th of 9 buttons, clockwise from the top
            let button = CGPoint(x: center.x + CGFloat(76 * cos(a)), y: center.y + CGFloat(76 * sin(a)))
            await glide(to: button, duration: 0.45)
            await finger.press {
                m.setSketchTool(.circle)
                PencilPaletteState.shared.dismiss()
            }
            await wait(0.3)
        }
        await tapSketch(Vec2(0, -3), touch: .pencil)
        await tapSketch(Vec2(5, -3), touch: .pencil, after: 0.4)

        // A finger turns the view.
        await finger.use(pencil: false)
        if let r = m.renderer {
            var cam = r.camera
            cam.pitch = max(cam.pitch - 0.55, 0.4)
            cam.yaw -= 0.35
            await orbitDrag(to: cam, dx: 150, dy: 70, duration: 1.3)
        }
        await wait(0.5)
    }

    // MARK: 10 · Tutorials (≈ 14 s)

    func playTutorials() async {
        let m = model
        await wait(0.6)
        await tap("toolbar.view", label: "View", guess: toolbarGuess(270)) { [weak self] in
            self?.hooks?.showTutorials.wrappedValue = true
        }
        await wait(2.8)
        await tap("tutorial.card.firstPart") { [weak self] in
            if !DemoAnchors.shared.perform("tutorial.card.firstPart") {
                self?.hooks?.showTutorials.wrappedValue = false
                self?.hooks?.tutorial.wrappedValue = .start(.firstPart, in: m)
            }
        }
        await wait(2.2)  // the coach card appears and says what to do
        await tap("empty.sketch") { m.startSketch() }
        await wait(2.4)  // the coach follows: next step
    }
}
#endif
