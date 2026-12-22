import Foundation

/// `-formwerkToolWalk`: uses the app the way a person does. Draws by tapping, types sizes without Return,
/// opens every tool, applies it, undoes and redoes it, and saves and reopens the design.
/// Unlike the unit tests this goes through the editor itself; unlike the demo mode it takes no shortcuts.
@MainActor
extension SelfTest {
    static var walkRequested: Bool { CommandLine.arguments.contains("-formwerkToolWalk") }

    static func walk() {
        Task { @MainActor in
            var ok = 0, bad = 0
            @MainActor func check(_ name: String, _ good: Bool, _ detail: @autoclosure () -> String = "") {
                if good { ok += 1 } else { bad += 1 }
                print("WALK \(good ? "OK  " : "FAIL") \(name)\(good ? "" : "  → \(detail())")"); fflush(stdout)
            }

            // 1. "New Design" makes its document on a background thread: it must not need the main thread.
            let doc = await withCheckedContinuation { c in
                DispatchQueue.global().async { c.resume(returning: FormwerkDocument.new()) }
            }
            check("New Design (background thread)", doc.design.features.isEmpty)
            for t in TemplateKind.allCases {
                let d = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: t.design()) } }
                check("Template \(t.rawValue)", !d.features.isEmpty)
            }

            // 2. The editor.
            let model = EditorModel(document: doc)
            let undo = UndoManager()
            undo.groupsByEvent = false
            model.undoManager = undo
            guard let r = model.renderer else { check("3D view", false, "no Metal"); exit(1) }
            r.setOffscreenSize(CGSize(width: 1000, height: 700))
            await built(model)

            @MainActor func tap(_ x: Double, _ y: Double, _ touch: ViewportTouch = .finger) {
                guard let p = model.screenPoint(Vec2(x, y)) else { return }
                model.viewportTap(p, extend: false, touch: touch)
            }
            @MainActor func step(_ body: () -> Void) async { undo.beginUndoGrouping(); body(); await built(model); undo.endUndoGrouping() }

            // 3. Sketch with finger taps, also after a Pencil was used.
            let yaw = r.camera.yaw, pitch = r.camera.pitch
            model.startSketch(); r.finishMotion()
            check("Sketch looks straight down", abs(r.camera.pitch - Camera.maxPitch) < 0.01, "pitch \(r.camera.pitch)")
            PencilDrawing.pencilSeen = true
            model.setSketchTool(.rectangle)
            tap(-20, -15); tap(20, 15)
            check("Rectangle with finger taps after Pencil use", model.sketch?.sketch.curves.count == 4, "\(model.sketch?.sketch.curves.count ?? -1) curves")
            PencilDrawing.pencilSeen = false

            // 4. Dimensions: typed and taken by tapping elsewhere, not with Return.
            model.setSketchTool(.dimension)
            tap(0, -15)
            if let id = model.sketch?.editingDimension {
                model.dimensionDraft = (id, 60)
                tap(300, 300)
                check("Typed dimension counts without Return", model.sketch?.sketch.constraint(id)?.value == 60 && model.sketch?.editingDimension == nil)
                let n = model.sketch?.sketch.constraints.count ?? 0
                if let c = model.sketch?.sketch.constraint(id)?.refs.first, let line = model.sketch?.sketch.curve(c), let sk = model.sketch?.sketch {
                    let (a, b) = sk.lineEnds(line), m = (a + b) * 0.5
                    tap(m.x + 3, m.y)
                    check("Second tap opens the same dimension", model.sketch?.editingDimension == id && model.sketch?.sketch.constraints.count == n)
                }
            } else { check("Dimension tool", false, "no dimension opened") }
            check("Areas found", model.sketch?.regions.count == 1, "\(model.sketch?.regions.count ?? -1)")
            await step { model.finishSketch() }
            r.finishMotion()
            check("Sketch saved", model.design.features.count == 1)
            check("View turns back after the sketch", abs(r.camera.yaw - yaw) < 1e-6 && abs(r.camera.pitch - pitch) < 1e-6, "pitch \(r.camera.pitch)")
            check("Area is selected", model.selectedRegions.count == 1)

            // 5. Angle: two lines tapped one after the other.
            do {
                let m = EditorModel(document: FormwerkDocument())
                m.renderer?.setOffscreenSize(CGSize(width: 1000, height: 700))
                await built(m)
                m.startSketch(); m.renderer?.finishMotion()
                m.changeSketch { sk in
                    let a = sk.addPoint(Vec2(-20, 0)), b = sk.addPoint(Vec2(20, 0)), c = sk.addPoint(Vec2(0, 25))
                    sk.addLine(a, b); sk.addLine(b, c)
                }
                m.setSketchTool(.dimension)
                for p in [Vec2(-6, 0), Vec2(9.2, 13.5)] { if let s = m.screenPoint(p) { m.viewportTap(s, extend: false, touch: .finger) } }
                let kinds = m.sketch?.sketch.constraints.filter { $0.kind.isDimension }.map(\.kind) ?? []
                check("Dimension: line, line → one angle", kinds == [.angle], "\(kinds)")
                m.cancelSketch()
            }

            // 6. Every tool: open, apply, undo, redo.
            @MainActor func use(_ kind: ToolKind, bodies: Int? = nil, _ select: () -> Void, change: () -> Void = {}) async {
                model.selection = []
                select()
                let before = model.design
                model.start(kind)
                await built(model)
                guard model.tool?.kind == kind else { check("\(kind.rawValue) opens", false, model.toast?.text ?? "nothing happened"); return }
                change()
                await built(model)
                if case .error(let e)? = model.tool?.status { check(kind.rawValue, false, e); model.cancelTool(); await built(model); return }
                await step { model.applyTool() }
                let after = model.design
                let status = after.features.last.flatMap { model.output.statuses[$0.id] }
                let valid = model.output.bodies.allSatisfy { $0.isValid && $0.props.volume > 0 }
                check(kind.rawValue, after.features.count == before.features.count + 1 && status == .ok && valid
                      && (bodies == nil || model.output.bodies.count == bodies),
                      "steps \(before.features.count)→\(after.features.count), status \(status.map { "\($0)" } ?? "-"), bodies \(model.output.bodies.count), valid \(valid)")
                undo.undo(); await built(model)
                check("\(kind.rawValue) undo", model.design == before)
                undo.redo(); await built(model)
                check("\(kind.rawValue) redo", model.design == after)
            }
            @MainActor func face(_ n: Vec3) -> Selection? {
                for b in model.output.bodies { if let f = b.faces.first(where: { $0.isPlanar && $0.normal.dot(n) > 0.99 }) { return .face(body: b.id, face: f.index) } }
                return nil
            }
            @MainActor func body(_ i: Int) -> Selection? { i < model.output.bodies.count ? .body(model.output.bodies[i].id) : nil }
            let region = model.selection
            await use(.extrude, bodies: 1, { model.selection = region }, change: { model.updateTool { t in
                if case .extrude(var e) = t.feature.operation { e.distance = 12; t.feature.operation = .extrude(e) } } })
            await use(.fillet, bodies: 1) {
                if let b = model.output.bodies.first, let e = b.edges.first(where: { abs($0.start.z - $0.end.z) > 5 }) { model.selection = [.edge(body: b.id, edge: e.index)] }
            }
            await use(.chamfer, bodies: 1) {
                if let b = model.output.bodies.first, let e = b.edges.last(where: { $0.kind == .line && abs($0.start.z - $0.end.z) > 5 && $0.length > 11 }) { model.selection = [.edge(body: b.id, edge: e.index)] }
            }
            await use(.shell, bodies: 1) { model.selection = [face(Vec3(0, 0, -1))].compactMap { $0 } }
            await use(.pushPull, bodies: 1) { model.selection = [face(Vec3(0, 0, 1))].compactMap { $0 } }
            await use(.hole, bodies: 1) { model.selection = [face(Vec3(0, 0, 1))].compactMap { $0 } }
            await use(.text, bodies: 1) { model.selection = [face(Vec3(0, 0, 1))].compactMap { $0 } }
            // Hollow with text on the lid: a valid part or a clear message, never a damaged one.
            model.selection = [face(Vec3(0, 0, -1))].compactMap { $0 }
            model.start(.shell); await built(model)
            if case .error(let e)? = model.tool?.status { check("shell with text says why not", e == Msg.cantHollow, e) }
            else { check("shell with text is valid", model.output.bodies.allSatisfy(\.isValid)) }
            model.cancelTool(); await built(model)
            await use(.box, bodies: 2, {}, change: { model.updateTool { t in
                if case .primitive(var p) = t.feature.operation { p.origin = Vec3(50, 0, 0); t.feature.operation = .primitive(p) } } })
            await use(.cylinder, bodies: 3, {}, change: { model.updateTool { t in
                if case .primitive(var p) = t.feature.operation { p.origin = Vec3(60, 10, 10); t.feature.operation = .primitive(p) } } })
            await use(.combine, bodies: 2) { model.selection = [body(1), body(2)].compactMap { $0 } }
            await use(.move, bodies: 2, { model.selection = [body(1)].compactMap { $0 } }, change: { model.updateTool { t in
                if case .transform(var m) = t.feature.operation { m.translation.y = 40; t.feature.operation = .transform(m) } } })
            await use(.mirror) { model.selection = [body(1)].compactMap { $0 } }
            await use(.pattern) { model.selection = [body(1)].compactMap { $0 } }
            await use(.split) { model.selection = [body(1)].compactMap { $0 } }

            // 7. Tools that need a second sketch, in a fresh design.
            await twoSketches(check)

            // 8. Measure and then a tool: the preview has to appear.
            model.start(.measure); model.start(.box); await built(model)
            let withPreview = model.output.bodies.count
            model.cancelTool(); await built(model)
            check("Box after Measure shows a preview", withPreview == model.output.bodies.count + 1)

            // 9. Extrude straight from an open sketch.
            model.startSketch(); model.changeSketch { sk in sk.addCircle(center: sk.addPoint(Vec2(-80, 0)), radius: 6) }
            await step { model.start(.extrude) }
            await built(model)
            check("Extrude from an open sketch", model.tool?.kind == .extrude && model.sketch == nil, model.toast?.text ?? "")
            model.cancelTool(); await built(model)

            // 10. Print check: a result that comes too late is ignored.
            model.runPrintCheck(); model.endPrintCheck()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            check("Closed print check stays closed", model.printCheck == nil)
            await step { model.autoOrient() }
            for _ in 0..<60 where model.printCheck == nil && model.recheckPrintAfterBuild { try? await Task.sleep(nanoseconds: 50_000_000) }
            check("Auto-orient", model.output.bodies.allSatisfy { $0.isValid }); model.endPrintCheck()

            // 11. Looks: section, orthographic zoom, render picture.
            model.toggleOrthographic(); model.fitView(animated: false)
            let far = r.pick(at: CGPoint(x: 500, y: 350))
            r.camera.distance = 5; let near = r.pick(at: CGPoint(x: 500, y: 350))
            check("Orthographic zoom keeps the part", far == nil || near != nil)
            model.toggleOrthographic(); model.toggleSection(); model.toggleSection()
            model.viewMode = .render
            check("Render picture", r.renderImage(width: 1200, height: 800) != nil)
            model.viewMode = .working

            // 12. Save and reopen.
            let data = try? JSONEncoder().encode(doc.design)
            let back = data.flatMap { try? JSONDecoder().decode(Design.self, from: $0) }
            check("Save and reopen", back == doc.design)

            // 10. Design assistant, without its language model.
            await assistant { check($0, $1, $2) }

            print("WALK DONE \(ok) ok, \(bad) failed"); fflush(stdout)
            exit(bad == 0 ? 0 : 1)
        }
    }

    /// Insert, change, a second part beside it, undo, hand edits.
    private static func assistant(_ report: (String, Bool, String) -> Void) async {
        func check(_ name: String, _ good: Bool, _ detail: String = "") { report(name, good, detail) }
        let doc = FormwerkDocument.new()   // the editor only holds it weakly
        defer { withExtendedLifetime(doc) {} }
        let m = EditorModel(document: doc), undo = UndoManager()
        undo.groupsByEvent = false
        m.undoManager = undo
        m.renderer?.setOffscreenSize(CGSize(width: 1000, height: 700))
        await built(m)
        @MainActor func plan(_ p: PartPlan, changing: Bool) async -> Bool {
            undo.beginUndoGrouping()
            defer { undo.endUndoGrouping() }
            guard (try? await m.assistant.build(p, changing: changing)) != nil else { return false }
            for _ in 0..<200 where m.revealEnd != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            await built(m)
            return true
        }
        func failed() -> [String] { m.output.statuses.values.compactMap { if case .error(let e) = $0 { return e } else { return nil } } }
        var box = PartPlan(kind: .box)
        box.width = 80; box.depth = 50; box.height = 30; box.name = "Test"
        let inserted = await plan(box, changing: false)
        check("Assistant designs a box", inserted && m.output.bodies.count == 1 && failed().isEmpty && abs(m.output.bounds.size.x - 80) < 0.01, "\(failed())")
        check("Assistant part can be changed", m.assistant.canChange && m.assistant.plan == box)
        let first = m.design
        box.height = 40; box.extra = true
        let changed = await plan(box, changing: true)
        check("Assistant changes the box", changed && m.output.bodies.count == 2 && failed().isEmpty && Set(first.features.map(\.id)).isSubset(of: m.design.features.map(\.id)),
              "\(m.output.bodies.count) bodies \(failed())")
        undo.undo(); await built(m)
        check("One undo takes the change back", m.design == first && m.assistant.plan?.height == 30, "\(m.assistant.plan?.height ?? -1)")
        undo.redo(); await built(m)
        check("Redo brings it again", m.assistant.plan?.height == 40)
        m.assistant.startsNew = true
        check("New part starts afresh", !m.assistant.canChange)
        var gear = PartPlan(kind: .gear)
        gear.count = 24
        let right = m.output.bounds.max.x, second = await plan(gear, changing: false)
        let beside = abs(m.output.bounds.max.x - right - 10 - m.assistant.size.x) < 0.1
        check("Second part stands beside the first", second && m.output.bodies.count == 3 && failed().isEmpty && beside, "\(m.output.bodies.count) bodies")
        if let i = m.design.features.lastIndex(where: { $0.kind == .extrude }), case .extrude(var e) = m.design.features[i].operation {
            var d = m.design
            e.distance += 5
            d.features[i].operation = .extrude(e)
            undo.beginUndoGrouping(); m.commit(d, action: "Edit"); await built(m); undo.endUndoGrouping()
            check("Hand edits are never overwritten", m.assistant.plan?.kind != .gear)
        }
    }

    private static func twoSketches(_ check: (String, Bool, @autoclosure () -> String) -> Void) async {
        func sketch(_ name: String, _ plane: OriginPlane, _ offset: Double, _ build: (inout Sketch) -> Void) -> Feature {
            var sk = Sketch(); build(&sk)
            return Feature(name: name, operation: .sketch(SketchFeature(plane: .origin(plane, offset: offset), sketch: sk)))
        }
        for kind in [ToolKind.revolve, .sweep, .loft] {
            var d = Design()
            let base = sketch("Sketch 1", .xy, 0) { sk in sk.addCircle(center: sk.addPoint(Vec2(kind == .revolve ? 20 : 0, 0)), radius: 4) }
            let path = sketch("Sketch 2", .xz, 0) { sk in sk.addLine(sk.addPoint(Vec2(0, 0)), sk.addPoint(Vec2(0, 30))) }
            let top = sketch("Sketch 2", .xy, 25) { sk in sk.addCircle(center: sk.addPoint(Vec2(0, 0)), radius: 9) }
            d.features = kind == .revolve ? [base] : kind == .sweep ? [base, path] : [base, top]
            let m = EditorModel(document: FormwerkDocument(design: d))
            await built(m)
            m.selection = kind == .sweep ? [.region(sketch: base.id, index: 0), .sketchLine(sketch: path.id, curve: path.sketch!.sketch.curves[0].id)]
                : kind == .loft ? [.region(sketch: base.id, index: 0), .region(sketch: top.id, index: 0)] : [.region(sketch: base.id, index: 0)]
            m.start(kind); await built(m); m.applyTool(); await built(m)
            check(kind.rawValue, m.output.bodies.count == 1 && m.output.bodies[0].isValid, "\(m.output.bodies.count) bodies, \(m.output.statuses.values.map { "\($0)" }) \(m.toast?.text ?? "")")
        }
    }

    private static func built(_ model: EditorModel) async {
        try? await Task.sleep(nanoseconds: 60_000_000)
        for _ in 0..<600 where model.isBuilding { try? await Task.sleep(nanoseconds: 50_000_000) }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}
